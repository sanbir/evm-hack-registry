# Filament: a second joiner replaces the option token, so the first winner is paid nothing

> **Vulnerability classes:** `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice wagered 1000 USDC on the winning option and receives 0. Bob nets +1000 USDC |
| **Vulnerable contract** | `Duel.joinDuel` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (Bob) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Option token is redeployed per joiner and the mapping is overwritten |

## TL;DR

`joinDuel` deploys a new `OptionToken` for every join and stores that address at `optionIndexToOptionToken[duelId][optionIndex]`. Alice joins first and is minted 1000 tokens. Bob joins the same duel, the same option string, and the same index. His token replaces Alice's in the mapping. Payout uses `_getUserDuelOptionShare` on whatever address is stored now. Alice's balance of that token is 0, so her share is 0. Bob receives the whole 2000 USDC pot.

## The vulnerable code

```solidity
OptionToken newOptionToken = new OptionToken(_option, _option); // @> VULN
optionIndexToOptionToken[_duelId][_optionsIndex] = address(newOptionToken);
```

```solidity
address optionToken = optionIndexToOptionToken[_duelId][_optionIndex];
uint256 optionTokenBalance = IERC20(optionToken).balanceOf(_user);
uint256 totalOptionTokenSupply = IERC20(optionToken).totalSupply();
optionShare = (optionTokenBalance * 1e18) / totalOptionTokenSupply;
```

`joinDuelFixed` mints the token already stored for that index. Both bettors then hold 1000 of the same token, each share is one half, and each receives 1000 USDC back.

## Root cause

The option index is supposed to identify one token for every bettor on that outcome. Deploying a new token on every join means only the last bettor's balance is visible at settlement.

## Preconditions

- Two users join the same `duelId` and the same option index.
- The option wins, so settlement pays that index's token balances.
- The first user has not been migrated onto the replacement token.

## Attack walkthrough

1. Alice deposits 1000 USDC. Her option token is stored for duel `"1"`, index 0.
2. Bob calls `joinDuel` with the same ids and deposits 1000 USDC. A second token is deployed and stored over the first.
3. `distribute` reads Bob's token. Alice's share is 0. Bob's share is 1e18.
4. The 2000 USDC pot is transferred to Bob. Alice's balance stays 0. Bob started the call with 1000 USDC, so the measured profit is 1000.

## Diagrams

```mermaid
flowchart TD
    A["Alice is minted 1000 of option token A"] --> B["Bob joins the same option index"]
    B --> C["A new token B is stored over token A"]
    C --> D["Share math reads token B and Alice's balance is 0"]
    D --> E["Bob receives the 2000 USDC pot and Alice receives 0"]
```

## Impact

A user who backed the winning option loses the entire stake and any share of the pot. Here that is Alice's 1000 USDC, taken by the later joiner.

## Fix

**Reuse the option token already stored for the option instead of deploying a new one.**
`joinDuel` first reads `optionIndexToOptionToken[_duelId][_optionsIndex]`. Only when nothing is
stored yet does it deploy an `OptionToken` and store it; every join then mints the token it found.
The storage layout and the external interface are unchanged, and the PoC's `joinDuelFixed` is
left as it is.

```diff
     function joinDuel(string memory _duelId, uint256 _optionsIndex, string memory _option, uint256 amount) external {
-        OptionToken newOptionToken = new OptionToken(_option, _option); // @> VULN: a second join deploys a new option token; the next store overwrites the old one
-        optionIndexToOptionToken[_duelId][_optionsIndex] = address(newOptionToken);
-        // FIX: if a token is already stored for this index, mint that token instead
+        address optionToken = optionIndexToOptionToken[_duelId][_optionsIndex]; // FIX: reuse the token already stored for this option
+        if (optionToken == address(0)) {
+            optionToken = address(new OptionToken(_option, _option)); // FIX: only the option's first joiner deploys its token
+            optionIndexToOptionToken[_duelId][_optionsIndex] = optionToken;
+        }
         require(usdc.transferFrom(msg.sender, address(this), amount), "pay");
-        newOptionToken.mint(msg.sender, amount);
+        OptionToken(optionToken).mint(msg.sender, amount);
         pot += amount;
     }
```

**Why it stops the exploit.** The theft depends on Bob's join replacing Alice's token in the
mapping, so that settlement reads a token in which Alice holds nothing. With the fix, Bob's join
finds Alice's token already stored, skips the deploy, and mints his 1000 on that same token (supply
2000). `distribute` then computes a share of 5e17 for each of them and pays 1000 USDC to Alice and
1000 to Bob. The run's check that Alice's share is 0 reverts with `alice share is 0`, and the whole
run is rolled back: Bob keeps only his own 1000 USDC and Alice's 1000 stays in the duel.

**Provenance.** Zokyo's recommendation in the
[Filament report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-11-21-Filament.md):
if the option token is already deployed for an option, do not redeploy it or overwrite the
mapping. The finding is marked Resolved, but the report gives no fix commit and no Filament source
containing the fix could be found, so the patch implements that recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th.sol](patch/src/test/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th.sol);
[test/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th_patch.sol](test/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_winner_share_is_zero` (control, original code) | PASS: Alice's share 0, Bob's 1e18; Alice paid 0, Bob holds the 2000 USDC pot |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `alice share is 0`; replaying Bob's join and `distribute` gives shares 5e17 / 5e17 and pays 1000 USDC to each |
| `test_patched_sameOptionSharesOneToken` (functionality) | PASS: 1000 and 3000 on option 0 share one token (supply 4000, shares 1/4 and 3/4, paid 1125 and 3375 of a 4500 pot); option 1 gets its own token |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed duel. "Go to the fix" stops on the check that finds Alice's token
already stored, so no new token is deployed.

## How to reproduce

```bash
cd 45831-users-can-lose-all-their-rewards-even-if-their-option-won-th_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-11-21-Filament.md
- Blamed logic: `joinDuel` option-token deploy and `_getUserDuelOptionShare`, as quoted by Zokyo
