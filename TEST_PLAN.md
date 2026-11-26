# ZYDAO Presale — BSC Testnet Pilot Test Plan

End-to-end rehearsal of the ZYDAO IDO presale on BSC Testnet, one day:
**2026-11-30, 10:00–15:00 CST**. This is the final rehearsal before the mainnet
deployment on 2026-12-01 and the public sale on 2026-12-02–12-24.

## 1. What is tested

Two pilot contracts (same sale window, same parameters) exercise both outcomes
of one contract — a single deployment cannot test both paths:

| Contract | Purpose | Expected outcome |
|---|---|---|
| Pilot A (refund path) | Small buys, total raised < 50 tBNB (soft cap) | Sale fails → every buyer refunds in full |
| Pilot B (success path) | 10 wallets × 5 tBNB = 50 tBNB (soft cap reached) | Sale succeeds → TGE 25% claimable at 15:00, rest vests linearly over 90 days |

Both contracts: sale 10:00–14:00 CST (`saleStart` 1796004000, `saleEnd`
1796018400), TGE 15:00 CST (`tge` 1796022000). Price 1 tBNB = 10,000,000
test tokens; per-wallet 0.1–5 tBNB; referral reward 5% (L1 2.5% / L2 1.5% /
L3 1%).

Deployed 2026-11-28 (before the test): one MockERC20 test token, Pilot A, Pilot
B. Each deployment is verified on BscScan and checked on-chain
(`REFERRAL()`, `OWNER()`, `RATE()`, caps, limits, timestamps).

## 2. Test wallets (10)

Buyers must bind their referrer (`bindReferrer`) before buying — the presale
contract snapshots the referral chain at buy time and cannot bind for them.
The test wallet is already bound on testnet (L1 = wallet 10); the other nine
bind first (9 transactions).

| # | Wallet | tBNB held (2026-11-26 evening) |
|---|---|---|
| 1 | `0x78B95696A0f1723C92B19FBE3387AE061A1EFbe5` | 0 |
| 2 | `0x6b2D1E1f0173C2d525dF47128EC46F5FfccE399E` | 0 |
| 3 | `0x35B1Ecf36C63575dFB8fC77E735077AF0DF23883` | 0.3 |
| 4 | `0x23dB0D8BA300c49441aF6FCfDDB16114aA763F99` | 0.3 |
| 5 | `0x4b0A68a1d19fE6f46F8351C763e7D57B0Fd100c6` | 0.3 |
| 6 | `0x13575321D0111431BD6FeC6b2f4dA2778212040f` | 0 |
| 7 | `0x9c7B36f02DdAdc14dc9310Cb70dBD63613558888` | ~0.098 |
| 8 | `0x3782a0593A48CA9AB3fe68d1d4e669AC07888888` (test wallet, deployer) | ~1.217 |
| 9 | `0x29D514f81EeD7CE7937192D98eA60d193EE0D7Fc` | ~0.1 |
| 10 | `0x5eB098127ADa503bA973EFAB118C09d54D71F666` | ~0.2 |
| **Total** | | **~2.515** |

## 3. Schedule (2026-11-30, CST)

- 09:00 — final balance check
- 10:00–14:00 — buys: Pilot A small buys (3 wallets × 0.1 tBNB); Pilot B
  10 wallets × 5 tBNB
- 14:00 — Pilot A sale ends below soft cap → refunds claimed in full
- 15:00 — Pilot B TGE → 25% claims; referral rewards verified on-chain

Total transactions on the day: ~40 (9 binds + 13 buys + 10 claims + refunds).

## 4. Funding needed — minimum additional amount: ~48 tBNB

| Item | tBNB |
|---|---|
| Pilot B buys: 10 wallets × 5 tBNB (per-wallet cap; soft cap 50) | 50.0 |
| Pilot A buys: 3 wallets × 0.1 tBNB (minimum to exercise the refund path; refunded in full afterwards) | 0.3 |
| Gas: 3 deployments (~0.017) + 9 binds + 13 buys + claims/refunds (~0.02) | ~0.05 |
| **Total required** | **~50.4** |
| Already held across the 10 wallets | ~2.5 |
| **Minimum additional amount requested** | **~48** |

Receiving wallet for the grant: `0x3782a0593A48CA9AB3fe68d1d4e669AC07888888`
(active test wallet, deployer of the pilot contracts).

## 5. Why the test cannot be split across multiple days

1. **The pilot rehearses a fixed one-day schedule.** Sale window and TGE are
   hard-coded timestamps in the contract. Splitting the test across days
   would require redeploying with different timestamps — a different test,
   not a rehearsal of the real sale mechanics.
2. **The success path needs all funds at once.** The 50 tBNB soft cap must be
   reached inside a single 4-hour sale window, with a 5 tBNB per-wallet cap.
   All 10 wallets must hold their 5 tBNB simultaneously during that window;
   funds arriving on later days cannot contribute to the same sale.
3. **Faucet drip rates cannot reach 50 tBNB before the test date.** The
   official faucet gives 0.3 tBNB per address per day — 3 tBNB/day across 10
   wallets — so accumulating 50 tBNB would take ~17 days, past the 2026-11-30
   test and the 2026-12-01 mainnet deployment.

## 6. Success criteria

- Pilot A: every buyer refunds in full after the failed sale.
- Pilot B: total raised ≥ 50 tBNB; TGE 25% claimable at 15:00; referral
  rewards (5% split L1 2.5% / L2 1.5% / L3 1%) recorded correctly.
- No transaction reverts other than the expected ones (e.g. buying after the
  sale ends, claiming before TGE).
