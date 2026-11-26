# ZYDAO Presale (IDO) Contracts — BSC Testnet Pilot

Public source for the ZYDAO fixed-price presale contract, published so the BNB Chain
support team can review it for a testnet funding request (support ticket
`10ab45a5-7b3f-4975-bf51-a6877afb926b`).

Project: **ZYDAO** (https://zydao.xyz) — token issuance / launchpad / DEX platform.
Mainnet sale: 2026-12-02 – 2026-12-24. Token launch: 2027-01-01.

## Contracts

| File | Purpose |
|---|---|
| `contracts/ZydaoPresale.sol` | Mainnet presale contract (the exact contract to be deployed on mainnet on 2026-12-01) |
| `contracts/ZydaoPresalePilot.sol` | Testnet pilot variant — **identical logic**. Only two constants differ: `REFERRAL` points to the testnet Referral contract and `OWNER` is the test wallet (the mainnet owner multisig has no code on testnet). Substituting the two mainnet addresses back produces byte-identical bytecode. |

Both contracts: Solidity 0.8.20, optimizer on (200 runs). 40/40 local tests pass
for each (see `TEST_PLAN.md`).

## Presale parameters (fixed, not changeable after deployment)

- Price: 1 BNB = 10,000,000 ZYDAO (same as listing price)
- Hard cap: 100 BNB; soft cap: 50 BNB
- Per-wallet: 0.1 – 5 BNB (cumulative)
- Sale window (mainnet): 2026-12-02 08:00 – 2026-12-25 08:00 CST
- Vesting: 25% at TGE (2027-01-01 08:00 CST), remaining 75% linear over 90 days
- Claim window: 12 months after TGE
- Referral reward: 5% of the buyer's ZYDAO (L1 2.5% / L2 1.5% / L3 1%), same vesting
- Refund: full refund only if the sale fails (raised < 50 BNB)
- Public sale (no whitelist)

## Already deployed on BSC Testnet (verifiable on BscScan)

- ZydaoReferral: `0xE783C93C653e202576509baa458269e211781FcA`
- Testnet factory: `0x988F36ac2a175165e403735658ACB22e1396F538`

The pilot presale contracts (MockERC20 test token + Pilot A + Pilot B) will be
deployed and verified on BSC Testnet on 2026-11-28; their addresses will be added
here once live.

## Test plan

See [`TEST_PLAN.md`](TEST_PLAN.md) — 10-wallet end-to-end test on 2026-11-30
(buy / refund / claim flows), including funding and gas breakdown.

License: MIT.
