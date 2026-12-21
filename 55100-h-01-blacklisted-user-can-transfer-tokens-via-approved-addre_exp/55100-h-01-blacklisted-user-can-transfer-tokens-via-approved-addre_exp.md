# beraBTC — a blacklisted holder still moves 1000 tokens through an approval

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre.md -->
<!-- date: 2025-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Terplayer beraBTC |
| **Finding** | Shieldify H-01, AuditVault 55100 |
| **Vulnerable code** | `notBlacklisted` on `transferFrom` checks only `msg.sender` |
| **Harm** | 1000 tokens move from a blacklisted holder to an approved spender |
| **Chain** | local synthetic |

## TL;DR

`notBlacklisted` reverts when `isBlacklisted[msg.sender]` is true. `transfer` and `transferFrom` both use it. The holder's own transfer reverts after they are blacklisted. `transferFrom` does not look at `from`, so a spender they approved beforehand moves the 1000. The fixed `transferFrom` also rejects a blacklisted `from`, and the 1000 stay.

## The vulnerable code

```solidity
modifier notBlacklisted() {
    // @> VULN: only the caller is checked. transferFrom never looks at `from`.
    if (isBlacklisted[msg.sender]) revert AccountIsBlacklisted();
    _;
}

function transferFrom(address from, address to, uint256 amount) public notBlacklisted returns (bool) {
    // spends `from`, who was never checked
}
```

## Root cause

The blacklist is applied to the caller of the token function. `transferFrom`'s caller is the spender, not the owner. An approval created before the blacklist is still a valid allowance, and the modifier never reads `from`.

## Preconditions

The holder has 1000 tokens and has approved the spender for 1000. The holder is then blacklisted. The spender is not blacklisted.

## Attack walkthrough

1. The holder is minted 1000 and approves the spender.
2. The holder is blacklisted. Their own `transfer` reverts.
3. The spender calls `transferFrom`. The modifier sees a non-blacklisted caller and the 1000 move.

The control uses a `transferFrom` that reverts when `from` is blacklisted. The same call reverts and the holder keeps 1000.

## Diagrams

```mermaid
flowchart TD
    A["Holder approves spender, then is blacklisted"] --> B["Holder transfer reverts"]
    B --> C["VULN: transferFrom checks only the caller"]
    C --> D["Spender receives 1000"]
    D --> E["Fixed transferFrom also checks from and the 1000 stay"]
```

## Impact

A blacklisted holder moves 1000 tokens through a pre-existing approval. The blacklist does not freeze that balance.

## Remediation

In `transferFrom`, reject the call when `from` is blacklisted as well as when `msg.sender` is blacklisted.

## Fix

**Reject transferFrom when the token owner is blacklisted.** `transferFrom` reverts with `AccountIsBlacklisted` when `from` is blacklisted. The `notBlacklisted` modifier still checks `msg.sender`. Storage layout and the external interface stay the same, and `BeraBitcoinFixed` is left unchanged.

```diff
     function transferFrom(address from, address to, uint256 amount) public virtual notBlacklisted returns (bool) {
+        if (isBlacklisted[from]) revert AccountIsBlacklisted();
         uint256 allowed = allowance[from][msg.sender];
         require(allowed >= amount, "allow");
         if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
```

**Why it stops the exploit.** The spender is not blacklisted, so `notBlacklisted` lets the call reach the body. `isBlacklisted[from]` is true for the holder, so `transferFrom` reverts `AccountIsBlacklisted` before the allowance is spent or the balance is debited. With the mint already committed, the holder still has 1000 and the spender's balance stays 0. `Exploit.run()` reverts with the same error, so that call rolls back and `stolen` stays 0.

**Provenance.** This is the check Shieldify recommended for H-01 in the [Terplayer beraBTC review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Terplayer-BeraBTC-Security-Review.md): `transferFrom` must reject a blacklisted token owner as well as a blacklisted caller. The report marks the finding Fixed at `bera-bitcoin` `4e6ba26757bed822416a51de3feba96ad469c158`. That repository is not publicly readable, so the patch applies the recommendation on this synthetic `BeraBitcoin`. The modifier already checks the caller; the added line checks `from`.

**Verified with Foundry.** The patched copy is
[patch/src/test/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre.sol](patch/src/test/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre.sol);
[test/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre_patch.sol](test/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_blacklisted_holder_moves_1000_via_approval` (control, original code) | PASS: the spender receives 1000, and the holder's own transfer stays blocked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `transferFrom` reverts `AccountIsBlacklisted`; holder balance 1000000000000000000000, spender balance 0; `Exploit.run()` reverts the same way and `stolen` stays 0 |
| `test_patched_honestTransferFromSucceeds` (honest transfers) | PASS: approved `transferFrom` of 400, a direct transfer of 100, then an unlimited allowance spends 50 and stays `type(uint256).max`; bob holds 550000000000000000000 and the holder keeps 450000000000000000000; a blacklisted caller still cannot `transfer` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `transferFrom`. "Go to the fix" stops on the `isBlacklisted[from]` check that reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre.md
- Shieldify report (Terplayer beraBTC, upgradeable ERC20, April 2025): https://github.com/shieldify-security/audits-portfolio-md/blob/main/Terplayer-BeraBTC-Security-Review.md
- Vulnerable code: `batoshidao/bera-bitcoin` `src/BeraBitcoin.sol` at `19d509911de64a062dfaeef33f14e26f08b23c10` (`notBlacklisted` and `transferFrom`).
