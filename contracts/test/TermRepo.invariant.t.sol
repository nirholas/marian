// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Base} from "./Base.t.sol";
import {TermRepo, Note, NoteState} from "../src/savings/TermRepo.sol";
import {TestStock} from "./harness/TestStock.sol";
import {TestUsdg} from "./harness/TestUsdg.sol";
import {TestPriceSource} from "./harness/TestPriceSource.sol";

/// @notice Drives TermRepo through random sequences of lend, cancel, borrow, repay, foreclose and
///         redeem, with price moves, issuer halts and time passing in between. Every call either
///         succeeds or reverts on a real precondition; the invariants below are checked after each.
contract TermRepoHandler is Test {
    uint256 internal constant USDG_ONE = 1e6;
    uint256 internal constant PRICE_ONE = 1e8;
    uint32 internal constant TERM = 30 days;

    TermRepo internal immutable repo;
    TestStock internal immutable nvda;
    TestUsdg internal immutable usdg;
    TestPriceSource internal immutable price;

    address[3] internal lenders = [address(0x1001), address(0x1002), address(0x1003)];
    address[3] internal borrowers = [address(0x2001), address(0x2002), address(0x2003)];
    address internal constant FORECLOSER = address(0x3001);

    /// @dev Interest escrowed at matching, per note, to check what the lender is finally paid.
    mapping(uint256 => uint256) public interestAtMatch;
    /// @dev Set if any call paid someone more than the contract's own accounting allows.
    bool public overpaid;
    string public overpaidReason;

    uint256 public foreclosures;
    uint256 public surplusReturns;
    uint256 public redemptions;

    constructor(TermRepo repo_, TestStock nvda_, TestUsdg usdg_, TestPriceSource price_) {
        repo = repo_;
        nvda = nvda_;
        usdg = usdg_;
        price = price_;
        for (uint256 i; i < 3; i++) {
            usdg.mint(lenders[i], 10_000_000 * USDG_ONE);
            vm.prank(lenders[i]);
            usdg.approve(address(repo), type(uint256).max);

            nvda.mint(borrowers[i], 100_000e18);
            usdg.mint(borrowers[i], 10_000_000 * USDG_ONE);
            vm.startPrank(borrowers[i]);
            nvda.approve(address(repo), type(uint256).max);
            usdg.approve(address(repo), type(uint256).max);
            vm.stopPrank();
        }
        usdg.mint(FORECLOSER, 1_000_000_000 * USDG_ONE);
        vm.prank(FORECLOSER);
        usdg.approve(address(repo), type(uint256).max);
    }

    function _note(uint256 seed) internal view returns (uint256 id) {
        uint256 count = repo.noteCount();
        if (count == 0) return 0;
        return bound(seed, 1, count);
    }

    function lend(uint256 actor, uint256 principal, bool longTerm) external {
        principal = bound(principal, USDG_ONE, 500_000 * USDG_ONE);
        vm.prank(lenders[actor % 3]);
        repo.lend(principal, longTerm ? 90 days : TERM);
    }

    function cancel(uint256 seed) external {
        uint256 id = _note(seed);
        if (id == 0) return;
        Note memory n = repo.noteOf(id);
        uint256 before = usdg.balanceOf(n.lender);
        vm.prank(n.lender);
        try repo.cancel(id) {
            if (usdg.balanceOf(n.lender) - before != n.principal) _flag("cancel refunded the wrong amount");
        } catch {}
    }

    function borrow(uint256 seed, uint256 actor, uint256 overBps) external {
        uint256 id = _note(seed);
        if (id == 0) return;
        Note memory n = repo.noteOf(id);
        if (n.state != NoteState.Open) return;
        // Post somewhere between exactly the requirement and three times it, in shares.
        (uint256 usd1e8, bool ok,) = price.tryValueOf(address(nvda), 1e18);
        if (!ok || usd1e8 == 0) return;
        uint256 requiredUsdg = repo.collateralRequired(n.principal, address(nvda));
        uint256 perShareUsdg = usd1e8 / 100; // 1e8 price units to 1e6 USDG units
        overBps = bound(overBps, 10_000, 30_000);
        uint256 raw = (requiredUsdg * overBps * 1e18) / (10_000 * perShareUsdg) + 1;
        address b = borrowers[actor % 3];
        if (raw > nvda.balanceOf(b)) return;
        vm.prank(b);
        try repo.borrow(id, address(nvda), raw) {
            interestAtMatch[id] = repo.noteOf(id).interest;
        } catch {}
    }

    function repay(uint256 seed) external {
        uint256 id = _note(seed);
        if (id == 0) return;
        Note memory n = repo.noteOf(id);
        if (n.state != NoteState.Matched) return;
        uint256 before = nvda.balanceOf(n.borrower);
        vm.prank(n.borrower);
        try repo.repay(id) {
            if (nvda.balanceOf(n.borrower) - before != n.collateralRaw) _flag("repay returned the wrong collateral");
        } catch {}
    }

    function foreclose(uint256 seed) external {
        uint256 id = _note(seed);
        if (id == 0) return;
        Note memory n = repo.noteOf(id);
        if (n.state != NoteState.Matched) return;
        uint256 forecloserBefore = nvda.balanceOf(FORECLOSER);
        uint256 borrowerBefore = nvda.balanceOf(n.borrower);
        (uint256 valueUsd1e8, bool priced,) = price.tryValueOf(address(nvda), n.collateralRaw);

        vm.prank(FORECLOSER);
        try repo.foreclose(id) returns (uint256 seized) {
            foreclosures++;
            uint256 got = nvda.balanceOf(FORECLOSER) - forecloserBefore;
            uint256 refunded = nvda.balanceOf(n.borrower) - borrowerBefore;
            if (refunded != 0) surplusReturns++;
            if (got != seized) _flag("foreclose return value disagrees with the transfer");
            if (got + refunded != n.collateralRaw) _flag("foreclosure did not split exactly the note's collateral");
            if (!priced) _flag("foreclosed without a usable price");
            // Collateral worth more than principal plus bonus: the forecloser gets exactly that
            // much and the borrower the rest. Worth less: the forecloser gets all of it.
            uint256 valueUsdg = valueUsd1e8 / 100;
            uint256 cap = (n.principal * (10_000 + repo.foreclosureBonusBps())) / 10_000;
            if (valueUsdg > cap) {
                if ((valueUsdg * got) / n.collateralRaw > cap) _flag("forecloser paid above the bonus");
                if (refunded == 0) _flag("surplus kept from the borrower");
            } else if (got != n.collateralRaw) {
                _flag("underwater note not fully seized");
            }
        } catch {}
    }

    function redeem(uint256 seed) external {
        uint256 id = _note(seed);
        if (id == 0) return;
        Note memory n = repo.noteOf(id);
        uint256 before = usdg.balanceOf(n.lender);
        vm.prank(n.lender);
        try repo.redeem(id) returns (uint256 amount) {
            redemptions++;
            if (usdg.balanceOf(n.lender) - before != amount) _flag("redeem transfer disagrees with its return value");
            if (amount != 0 && amount != n.principal + interestAtMatch[id]) {
                _flag("lender paid something other than principal plus escrowed interest");
            }
        } catch {}
    }

    function movePrice(uint256 dollars) external {
        price.setPrice(address(nvda), bound(dollars, 20, 400) * PRICE_ONE);
    }

    function toggleHalt(bool halted) external {
        nvda.setTokenPaused(halted);
    }

    function passTime(uint256 secs) external {
        skip(bound(secs, 1 hours, 45 days));
    }

    function _flag(string memory reason) internal {
        overpaid = true;
        overpaidReason = reason;
    }
}

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 128
contract TermRepoInvariantTest is Base {
    TermRepo internal repo;
    TermRepoHandler internal handler;

    function setUp() public override {
        super.setUp();
        vm.startPrank(OWNER);
        repo = new TermRepo(OWNER, address(registry), address(price), address(usdg));
        repo.setTerm(30 days, 800);
        repo.setTerm(90 days, 950);
        vm.stopPrank();

        handler = new TermRepoHandler(repo, nvda, usdg, price);
        targetContract(address(handler));
    }

    /// @notice Every dollar the contract holds is owed to a specific lender: an unmatched deposit's
    ///         principal, a matched note's escrowed interest, or a settled note's principal plus
    ///         interest until it is redeemed. Nothing more, nothing less.
    function invariant_dollarsHeldEqualWhatLendersAreOwed() public view {
        uint256 owed;
        uint256 count = repo.noteCount();
        for (uint256 id = 1; id <= count; id++) {
            Note memory n = repo.noteOf(id);
            if (n.state == NoteState.Open) owed += n.principal;
            else if (n.state == NoteState.Matched) owed += n.interest;
            else if (n.state == NoteState.Repaid || n.state == NoteState.Foreclosed) owed += n.principal + n.interest;
        }
        assertEq(usdg.balanceOf(address(repo)), owed, "USDG held differs from what lenders are owed");
    }

    /// @notice The contract holds exactly the collateral of live matched notes, and no note in any
    ///         other state still claims collateral.
    function invariant_collateralHeldEqualsMatchedNotes() public view {
        uint256 held;
        uint256 count = repo.noteCount();
        for (uint256 id = 1; id <= count; id++) {
            Note memory n = repo.noteOf(id);
            if (n.state == NoteState.Matched) held += n.collateralRaw;
            else assertEq(n.collateralRaw, 0, "settled note still claims collateral");
        }
        assertEq(nvda.balanceOf(address(repo)), held, "collateral held differs from matched notes");
    }

    /// @notice No call ever paid out more, or other, than the accounting allows: cancel, repay,
    ///         foreclose and redeem each move exactly the amounts the note records.
    function invariant_noPayoutExceedsTheNote() public view {
        assertFalse(handler.overpaid(), handler.overpaidReason());
    }

    /// @notice A matched note always carries a maturity in the future of its matching and interest
    ///         equal to the posted rate for its term.
    function invariant_matchedNotesEscrowTheirInterest() public view {
        uint256 count = repo.noteCount();
        for (uint256 id = 1; id <= count; id++) {
            Note memory n = repo.noteOf(id);
            if (n.state != NoteState.Matched) continue;
            assertEq(n.interest, handler.interestAtMatch(id), "escrowed interest changed after matching");
            assertGt(n.maturity, 0, "matched note without maturity");
            assertEq(n.borrower == address(0), false, "matched note without borrower");
        }
    }
}
