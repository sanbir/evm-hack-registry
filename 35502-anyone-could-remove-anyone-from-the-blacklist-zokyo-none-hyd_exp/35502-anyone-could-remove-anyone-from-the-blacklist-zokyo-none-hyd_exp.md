# Hydro — anyone can clear a DenyList entry and move the frozen balance

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/access-control/missing-modifier

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd_exp.sol](test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a blacklisted balance of **1,000 HYDRO** is unlisted by its holder and transferred out |
| **Protocol** | Hydro `remove_addr_from_blacklist` |
| **Vulnerable code** | The entry takes the current DenyList and an address and deletes it, with no owner check |
| **Bug class** | Missing owner check on a blacklist removal |
| **Finding** | Zokyo — Hydro, April 2024 · id 35502 |
| **Report** | [Zokyo Hydro, 23 April 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-04-23-Hydro.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd.md) |
| **Status** | The report marks the item Invalid; the missing check is reproduced here as described. The fixed function requires the owner. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`remove_addr_from_blacklist` takes the current DenyList and an address and removes that address. Other mutating functions in the same module check that the caller is the owner. This one does not.

A holder with **1,000 HYDRO** is blacklisted, so `transfer` reverts. They pass the one-address list and their own address. The flag clears. The **1,000 HYDRO** moves to the receiver.

The owner-checked function reverts for any other caller and the flag stays set.

`run()` does not warp. The Move entry is modeled as the Solidity function the report describes. The list argument is the DenyList the entry requires the caller to pass.

## The vulnerable code

```solidity
function removeAddrFromBlacklist(address[] calldata listed, address who) external {
    require(found, "listed");
    // @> VULN: the DenyList is updated with no owner == msg.sender check
    denylist[who] = false;
}
```

`transfer` then requires `!denylist[msg.sender]`. Once the flag is false, the frozen balance moves.

## Root cause

The deletion is authorized by possession of the list argument, not by the owner capability the other mutating functions take. Anyone who can pass the current list can drop any address that is on it, including themselves.

## Preconditions

- The holder is on the DenyList and has a balance of **1,000 HYDRO**.
- `transfer` reverts while the flag is set.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Read `denylist[holder]`. It is true. The balance is **1,000 HYDRO**.
2. Call `removeAddrFromBlacklist([holder], holder)`. The caller is not the owner.
3. `denylist[holder]` is false.
4. `transfer` sends **1,000 HYDRO** to the receiver. The holder's balance is **0**.

Control: the same call from a non-owner on the fixed token reverts with `owner`. The address stays on the list.

## Diagrams

```mermaid
flowchart TD
  A["Holder has 1000 HYDRO and is on the DenyList"] --> B["transfer would revert"]
  B --> C["Holder calls removeAddrFromBlacklist with the current list"]
  C --> D["No owner check runs"]
  D --> E["denylist flag becomes false"]
  E --> F["1000 HYDRO is transferred to the receiver"]
  F --> G["The owner-checked function reverts for this caller"]
```

## Impact

**1,000 HYDRO** that the blacklist was holding in place moves to an arbitrary receiver. The owner is not involved.

## Remediation

Take the owner capability as an argument and require `owner == msg.sender`, matching the other mutating functions in the module.

## Fix

**Require the token admin in removeAddrFromBlacklist.** Before it writes the DenyList, the function now
checks `require(msg.sender == ADMIN, "owner")`, the owner check the other mutating functions
already have. `ADMIN` is a constant on a previously blank line, so the storage layout, the constructor,
the external interface and every line number stay the same.

```diff
     address public owner;
     mapping(address => bool) public denylist;
     mapping(address => uint256) public balanceOf;
-
+    address internal constant ADMIN = 0x000000000000000000000000000000000000AD01; // FIX: holder of the Owner object
     constructor() {
         owner = msg.sender;
 ...
         require(found, "listed");
-        // @> VULN: the DenyList is updated with no owner == msg.sender check
+        require(msg.sender == ADMIN, "owner"); // FIX: only the owner may remove an address from the DenyList
         denylist[who] = false;
     }
```

**Why it stops the exploit.** Holding the current list no longer authorizes a removal. The
blacklisted holder's `removeAddrFromBlacklist([holder], holder)` reverts with `owner` before
`denylist[who]` is written. The holder stays on the DenyList, keeps its **1,000 HYDRO**, and the
receiver gets **0**. The admin can still unlist an address, after which transfers work again.

**Provenance.** Zokyo's recommendation: take the `Owner` object as an argument and check that its
`owner` field equals the transaction sender, as the module's other mutating functions do. The
report marks the item Invalid and links no fix, and no public Hydro source or fix commit was
found, so the patch applies the recommendation. One deviation: in this PoC the `Exploit`
deploys `HydroToken`, so the token's constructor-set `owner` is the blacklisted holder itself
(the walkthrough's "the caller is not the owner" does not hold for the model). A plain
`msg.sender == owner` check would let that call through, and the constructor takes no owner
argument, so the patched token pins the admin as a constant standing for the holder of Hydro's
`Owner` object.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd.sol](patch/src/test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd.sol);
[test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd_patch.sol](test/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unlists_and_moves_the_frozen_balance` (control, original code) | PASS: the flag clears and 1,000 HYDRO moves to the receiver |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `owner`; the holder is still listed and keeps 1,000 HYDRO, the receiver has 0 |
| `test_patched_strangerCannotUnlist` | PASS: another non-admin caller with a correct list reverts with `owner` |
| `test_patched_adminCanUnlistAndTransferResumes` (functionality) | PASS: the admin unlists the holder, who then transfers 400 of 1,000 HYDRO; a wrong list still reverts with `listed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the admin check that now reverts.

## Sources

- [AuditVault finding 35502](https://github.com/Auditware/AuditVault/blob/main/findings/35502-anyone-could-remove-anyone-from-the-blacklist-zokyo-none-hyd.md)
- [Zokyo Hydro, 23 April 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-04-23-Hydro.md)

### Taxonomy

- `severity/high`
- `vuln/access-control/missing-owner-check`
- `vuln/access-control/missing-modifier`
