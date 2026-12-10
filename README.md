# Marian

<!-- three.ws:badges -->
[![GitHub stars](https://img.shields.io/github/stars/nirholas/marian?style=flat&logo=github)](https://github.com/nirholas/marian/stargazers) [![Last commit](https://img.shields.io/github/last-commit/nirholas/marian?style=flat)](https://github.com/nirholas/marian/commits) [![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen?style=flat)](https://github.com/nirholas/marian/pulls) [![AI agent friendly](https://img.shields.io/badge/AI%20agents-AGENTS.md%20%2B%20llms.txt-6d5dfc?style=flat)](https://github.com/nirholas/marian/blob/HEAD/AGENTS.md)
<!-- /three.ws:badges -->


**Name your price. Get paid to wait.**

Marian is a set of Solidity contracts for Robinhood Chain, with a TypeScript SDK and a web app, that lets holders of tokenized equities write fully collateralised covered calls and cash-secured puts, borrow against their shares, lock dollars at a fixed term rate, and sell the payouts their shares will earn. All four share one asset registry and one halt-aware price source.

**Status:** no audit is recorded anywhere in the repo, and no mainnet deployment is claimed. The addresses in `packages/sdk/src/addresses.ts` are written by `scripts/demo.mjs` from a deployment onto a local fork. Foundry, Solidity 0.8.28, 105 contract tests (95 run offline, 10 fork tests need `RHC_RPC_URL`). There is no root `LICENSE` file, although the README says MIT, see [Licence](#licence).

Four things you can do with tokenized equities on [Robinhood Chain](https://robinhoodchain.blockscout.com),
each of which fits in one sentence and none of which asks you to learn a new word.

| | The sentence | What it actually is |
|---|---|---|
| **Paid orders** | Name the price you would happily sell at. Get paid to wait. If it gets there you sold at your price, and if it does not you just keep the cash. | A fully collateralised European covered-call and cash-secured-put venue with an on-chain Black-Scholes quote, a bounded volatility surface, and an always-on underwriter of last resort |
| **Borrow** | Get cash without selling. | An over-collateralised credit line whose loan-to-value carries an explicit, per-ticker premium for the risk that the issuer freezes your collateral |
| **Savings** | Lock dollars for a fixed term at a fixed rate. | A term repo in which the borrower escrows the entire term's interest at the moment of matching, so the rate is a balance rather than a forecast |
| **Payouts** | Take the payouts your shares will earn as cash today, and keep the shares. | A payout strip built on the only observable form a distribution takes on this chain, settling with no oracle in the path at all |

Everything shares one asset registry, one price source and one view of what a halt means, so a
ticker that is too thin to write an option on is also too thin to lend against.

---

## Why this chain, and why these four

Robinhood Chain carries 254 tokenized equities. Every one is a beacon proxy onto a single `Stock`
implementation, which means one interface describes all of them, and that implementation does three
things no ordinary ERC-20 does. Each of the four products above exists because of one of them.

**1. The issuer can freeze a token, and while frozen every transfer reverts.**
Not "liquidation becomes expensive". Liquidation becomes *impossible*, at any price, for an interval
nobody can bound in advance: the seizure is the transaction that reverts. A liquidator with infinite
capital and a 100% discount cannot act. No mainnet collateral has ever had this property, and
lending against it as though it were ordinary collateral is how a protocol finds out it wrote an
option it never priced. [`docs/halts.md`](docs/halts.md) is the full table of what works and what
does not during a halt, and every row of it is a test.

**2. A corporate action arrives as a change to one number, published in advance.**
`uiMultiplier` is how many economic shares one raw unit carries. A split, a reverse split and a
dividend all move it and move nothing else, and `newUIMultiplier`/`effectiveAt` publish the next
value *before* it lands. So an option series here can adjust its own strike ahead of a corporate
action rather than by memo afterwards, which is what stops a dividend dragging a covered call into
the money on a payout the writer was entitled to keep. See [`Corporate`](contracts/src/core/Corporate.sol).

**3. That same number is the only place a payout is observable.**
On 2026-09-10 all 38 liquid tickers were read directly. Exactly eight sat above `1e18` and they were
exactly the eight that pay a distribution; every other one sat at exactly `1e18`, to the wei.
Sampled backwards through the chain's history, each is a step function that moves once per payout.
That makes a payout strippable in the most literal way available anywhere in DeFi, and
[`AccrualStrip`](contracts/src/strip/AccrualStrip.sol) is what falls out.

**And there is no price oracle on this chain at all.** No Chainlink, no Pyth, no first-party feed.
There is a Uniswap v3 deployment with real depth in USDG pairs and an issuer publishing halt flags.
[`EquityOracle`](contracts/src/core/EquityOracle.sol) is what those two facts add up to, including
the five distinct reasons it refuses to answer, each a `PriceStatus` of its own (see [`docs/oracle.md`](docs/oracle.md)).

---

## Run it

The whole system, deployed against a fork of the real chain, in one command:

```bash
pnpm install
node scripts/demo.mjs            # fork, deploy, configure 12 verified tickers, seed, stay up
pnpm dev                         # the app, on http://localhost:5273
```

`scripts/demo.mjs --check` does the same and then asserts every surface answers before exiting, so
it works as a smoke test in a pipeline.

The fork is the point: every equity, pool, multiplier and halt flag is the real one, read from the
real chain, so the deployment is configured against the same facts a mainnet deployment would be.
Only block production and the dollars are local.

```bash
pnpm forge:test                  # 90 tests, no network needed
RHC_RPC_URL=https://rpc-robinhood.blockmachine.io pnpm fork:test   # 10 more, against the live chain
node scripts/check-web.mjs http://localhost:5273                   # every page, in a real browser
```

## Repository

```
contracts/          Foundry. 105 tests, 10 of them against the live chain.
  src/core/         AssetRegistry, EquityOracle, Corporate
  src/paid/         PaidOrders, OptionMath, VolSurface, UnderwriterVault, UniswapV3Venue
  src/credit/       CreditLine
  src/savings/      TermRepo
  src/strip/        AccrualStrip
packages/sdk/       Typed client. ABIs are generated from the build, never hand-written.
apps/web/           The four product surfaces.
scripts/            Chain measurement, deployment, and the browser check.
data/               What was measured off the chain, checked in, with the date it was measured.
docs/               How each piece works and why.
```

## Documentation

- [`docs/halts.md`](docs/halts.md) - what a halt breaks in each product, and how each one answers
- [`docs/paid-orders.md`](docs/paid-orders.md) - the venue: collateral, settlement, pricing, and who takes the other side
- [`docs/credit.md`](docs/credit.md) - the credit line and where the halt buffer comes from
- [`docs/savings.md`](docs/savings.md) - why the fixed rate is honest
- [`docs/payouts.md`](docs/payouts.md) - the strip, and the measurement it rests on
- [`docs/oracle.md`](docs/oracle.md) - pricing an equity on a chain with no oracle
- [`docs/measurements.md`](docs/measurements.md) - every chain fact this repo asserts, and how to re-derive it
- [`docs/deploy.md`](docs/deploy.md) - deploying, configuring and operating it

## What is deliberately not here

**No margin engine.** Every obligation is collateralised in full at the moment it is taken, so there
is no maintenance ratio and no liquidator in the options venue. That is not a shortcut. It is the
property that lets the product be described in one sentence honestly.

**No tranches, no autocallables, no delta-neutral basis vaults.** Each one requires a user to trust
a mechanism they cannot picture, and the last is where retail has historically been hurt worst.

**No dividend-yield projections.** The payouts page shows the accrual measured from the chain's own
history and says plainly that it is materially below the underlying company's real dividend. That
number is unflattering and it is the number.

## FAQ

### What is Marian?

A set of Solidity contracts (Foundry, Solidity 0.8.28) for Robinhood Chain's tokenized equities, plus a TypeScript SDK (`@marian/sdk`) and a Vite web app. It has four products: paid orders (covered calls and cash-secured puts, `PaidOrders`), borrowing (`CreditLine`), fixed-term savings (`TermRepo`) and payout strips (`AccrualStrip`).

### How do I run it?

`pnpm install`, then `node scripts/demo.mjs` forks Robinhood Chain, deploys every contract, configures 12 verified tickers, seeds the vault and lending pool, and stays up. `pnpm dev` serves the app on http://localhost:5273. `node scripts/demo.mjs --check` asserts every surface and exits. The contract tests alone are `pnpm forge:test`.

### Can a covered call be liquidated?

No. The writer's obligation is escrowed in full when the option is written (shares for a call, dollars for a put), so there is no margin engine, no maintenance ratio and no liquidator in the options venue. Settlement pays the long out of that escrow, not out of a counterparty's cash.

### What does a halt do to each product?

The issuer can pause a token, and while paused every transfer reverts. `EquityOracle` then answers `TokenPaused` instead of a price. `PaidOrders.settle` reverts with `PriceUnavailable` until the halt lifts. `CreditLine` prices the risk in with a per-ticker halt buffer that lowers borrowing capacity (`maxLtvBps * (1 - haltBufferBps)`), and `TermRepo` foreclosure defers during a halt with the claim unchanged. `docs/halts.md` has the full table, and each row is a test.

### Where does the price come from?

There is no Chainlink, Pyth or first-party feed on the chain, per `docs/oracle.md`. `EquityOracle` reads a Uniswap v3 pool's TWAP and refuses to answer when the token or its price is paused by the issuer, when a multiplier change is scheduled inside the blackout, when the TWAP is unavailable, or when the TWAP and the current tick disagree beyond a per-ticker band. Callers use `tryValueOf` (value plus reason) or `valueOf` (value or revert).

### Who can change settings?

The core contracts have an owner. The owner can allow buyers, the fee sink and the risk-free rate on `PaidOrders`, configure assets in `AssetRegistry` and `EquityOracle`, set terms on `TermRepo`, liquidation parameters on `CreditLine` and the fee on `AccrualStrip`, and allow reporters on `VolSurface`, which is itself bounded by a move limit, a vol range and a staleness cliff. Read the contracts before depending on them.

### Who takes the other side of a covered call?

`PaidOrders` polls up to eight registered `IOptionBuyer` contracts and routes the writer to the best bid. The protocol's own `UnderwriterVault` is one of them. It bids below the volatility surface (`volHaircutBps`) and takes an `edgeBps` cut, and `maxPremiumPerTradeUsdg`, `maxOpenPremiumUsdg` and `minCashBps` cap its exposure.

### Is it deployed, audited or licensed?

No audit is recorded in the repo. No mainnet deployment is claimed: `docs/deploy.md` describes a fork demo and the `Deploy.s.sol` script for a real network. The README says MIT, but there is no root `LICENSE` file.

### How do I deploy it to a real network?

`forge script script/Deploy.s.sol:Deploy --root contracts --rpc-url "$RHC_RPC_URL" --broadcast` with `USDG_ADDRESS` and `SWAP_ROUTER_02` set (`MARIAN_OWNER`, `FEE_SINK` and `USDG_DECIMALS` are optional). A fresh deployment is inert until each ticker is configured in `AssetRegistry`, `EquityOracle`, `UniswapV3Venue` and `VolSurface`, as `docs/deploy.md` lists.

## Licence

The README has always said MIT, but the repository has no root `LICENSE` file, so GitHub detects no licence. Until the owner adds one, treat the code as all rights reserved. (`plugins/marian-sdk` carries its own Apache-2.0 `LICENSE`.)

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=nirholas/marian&type=Date)](https://www.star-history.com/#nirholas/marian&Date)

<!-- three.ws:growth -->
## Support the project

If marian saves you time, **[star it on GitHub](https://github.com/nirholas/marian)**. Stars are how other developers and AI agents find the repositories worth trusting, and they cost you one click.

Know someone who would use it? [Post on X](https://twitter.com/intent/tweet?text=marian%3A%20Name%20your%20price&url=https%3A%2F%2Fgithub.com%2Fnirholas%2Fmarian) · [Share on Bluesky](https://bsky.app/intent/compose?text=marian%3A%20Name%20your%20price%20https%3A%2F%2Fgithub.com%2Fnirholas%2Fmarian) · [Share on LinkedIn](https://www.linkedin.com/sharing/share-offsite/?url=https%3A%2F%2Fgithub.com%2Fnirholas%2Fmarian) · [Submit to Hacker News](https://news.ycombinator.com/submitlink?u=https%3A%2F%2Fgithub.com%2Fnirholas%2Fmarian&t=marian%3A%20Name%20your%20price) · [Share on Reddit](https://www.reddit.com/submit?url=https%3A%2F%2Fgithub.com%2Fnirholas%2Fmarian&title=marian%3A%20Name%20your%20price)

## Built for AI agents too

Coding agents and LLM tooling can read this repo directly: [AGENTS.md](./AGENTS.md), [llms.txt](./llms.txt), [llms-full.txt](./llms-full.txt). Point an agent at `https://github.com/nirholas/marian` and it has the context it needs.

## More from the same author

- [All repositories by nirholas](https://github.com/nirholas/nirholas#readme): the full catalog, grouped by topic
- [three.ws](https://three.ws): the platform for 3D AI agents with Solana wallets, a skill marketplace and x402 payments
- Questions or ideas: [open an issue](https://github.com/nirholas/marian/issues) or [start a discussion](https://github.com/nirholas/marian/discussions)

## Contributors

[![Contributors](https://contrib.rocks/image?repo=nirholas/marian)](https://github.com/nirholas/marian/graphs/contributors)

<!-- /three.ws:growth -->
