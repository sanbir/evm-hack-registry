# PHI MaterialObject — anyone can burn another user's object

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Protocol** | PHI (Phimaterial) |
| **Finding** | Shieldify H-01, AuditVault 43697 |
| **Vulnerable code** | `MaterialObject.burnObject` |
| **Harm** | A stranger burns the holder's object 7. `ownerOf(7)` becomes `address(0)` and the balance goes from 1 to 0 |
| **Chain** | local synthetic |

## TL;DR

`burnObject(from, tokenid, amount)` and `burnBatchObject` forward to `_burn` / `_burnBatch` with no check that `msg.sender` is `from` and no operator approval. Any caller can pass any holder's address. For object 7 the holder starts as owner with balance 1. After the stranger's call, `ownerOf(7)` is `address(0)` and the balance is 0. Requiring `msg.sender == from` makes that call revert, and the holder keeps the object.

## The vulnerable code

The audited functions take an arbitrary `from` and burn it:

```solidity
// Function to burn an object
function burnObject(address from, uint256 tokenid, uint256 amount) external {
    // @> VULN: no check that msg.sender is `from` or an approved operator. super._burn destroys any holder's object and ownerOf becomes address(0).
    super._burn(from, tokenid, amount);
}

// Function to burn a batch of objects
function burnBatchObject(address from, uint256[] memory tokenids, uint256[] memory amounts) external {
    // @> VULN: same missing owner check on the batch path. Any caller can pass any `from`.
    super._burnBatch(from, tokenids, amounts);
}
```

`_burn` decrements `balanceOf[from][tokenid]` and, when that hits 0, writes `ownerOf[tokenid] = address(0)`.

The report's fix for an externally callable burn is to drop `from` and pass `msg.sender`. The control keeps `from` but reverts unless `msg.sender == from`.

## Root cause

The burn entry points were written so craft logic could name the account to debit, and that parameter was left callable by anyone. Nothing ties `from` to `msg.sender` or to an approval. The debit and the owner clear both trust the caller-supplied address.

## Preconditions

Object 7 has been minted to the holder with amount 1, so `ownerOf(7)` is the holder and `balanceOf(holder, 7)` is 1. The caller is any other address. No craft-logic role, signature, or approval is required.

## Attack walkthrough

1. Object 7 is minted to the holder. `ownerOf(7)` is the holder and the balance is 1.
2. The attacker calls `burnObject(holder, 7, 1)`. The attacker is not the holder.
3. `super._burn` does not look at `msg.sender`. It debits the holder's balance from 1 to 0.
4. Because the balance is now 0 and the owner was the holder, `ownerOf(7)` is set to `address(0)`.
5. The holder reads back balance 0 and owner `address(0)`. One object was destroyed.

The control uses the same mint and the same caller. `burnObject` reverts with `owner`. `ownerOf(7)` is still the holder and the balance is still 1.

## Diagrams

```mermaid
flowchart TD
    A["Holder owns object 7 with balance 1"] --> B["Stranger calls burnObject with from = holder"]
    B --> C["burnObject does not check msg.sender"]
    C --> D["super._burn debits the holder's balance"]
    D --> E["ownerOf of object 7 is set to address 0"]
    E --> F["Holder balance is 0 and the object is gone"]
```

## Impact

The holder loses object 7. `ownerOf(7)` changes from the holder to `address(0)`, and `balanceOf(holder, 7)` changes from 1 to 0. The attacker does not need to own the object or be approved. The same missing check is on `burnBatchObject`. A burn that requires `msg.sender == from` reverts for this caller, and the holder still owns object 7 with balance 1.

## Remediation

If `burnObject` is called by users, delete the `from` argument and pass `msg.sender` to `_burn`. If it is only called by craft logic, gate it with that role and have craft logic pass the user as `from`. Apply the same check to `burnBatchObject`, or remove the batch function if craft logic does not call it. That is the fix the report recommended and the team applied.

## Fix

**Gate burns with the craft-logic whitelist.** `burnObject` and `burnBatchObject` now use `onlyBurnWhitelist`, the check PHI shipped. The constructor pins a craft-logic address on `_burnWhitelist`. Storage of `ownerOf` and `balanceOf` is unchanged; the burn selectors stay the same. This is the fix PHI shipped ([MaterialObject.sol](https://github.com/PHI-LABS-INC/PHIMaterial/blob/ba8273811900b30ef10414b4ed4e7a1216cb1ebb/src/object/MaterialObject.sol)).

```diff
 contract MaterialObject is ObjectBase {
+    // Whitelist mapping for CraftLogic/UGCCraftLogic contracts
+    mapping(address => bool) private _burnWhitelist;
+
+    error UnauthorizedCaller();
+
+    constructor(address craftLogic) {
+        if (craftLogic == address(0)) revert UnauthorizedCaller();
+        _burnWhitelist[craftLogic] = true;
+    }
+
+    modifier onlyBurnWhitelist() {
+        if (!_burnWhitelist[msg.sender]) revert UnauthorizedCaller();
+        _;
+    }
+
     function mintObject(address to, uint256 tokenid, uint256 amount) external {
         _mint(to, tokenid, amount);
     }

     // Function to burn an object
-    function burnObject(address from, uint256 tokenid, uint256 amount) external {
-        // @> VULN: no check that msg.sender is `from` or an approved operator. super._burn destroys any holder's object and ownerOf becomes address(0).
+    function burnObject(address from, uint256 tokenid, uint256 amount) external onlyBurnWhitelist {
         super._burn(from, tokenid, amount);
     }

     // Function to burn a batch of objects
-    function burnBatchObject(address from, uint256[] memory tokenids, uint256[] memory amounts) external {
-        // @> VULN: same missing owner check on the batch path. Any caller can pass any `from`.
+    function burnBatchObject(address from, uint256[] memory tokenids, uint256[] memory amounts) external onlyBurnWhitelist {
         super._burnBatch(from, tokenids, amounts);
     }
```

**Why it stops the exploit.** The attacker calls `burnObject(holder, 7, 1)`. `onlyBurnWhitelist` reads `_burnWhitelist[msg.sender]`. The constructor pinned the craft-logic stand-in `address(0xC0A7)`, not this Exploit, so the call reverts with `UnauthorizedCaller` before `super._burn`. `run()` reverts with that error. After a fresh mint, the same stranger call still reverts, `ownerOf(7)` stays the holder, and `balanceOf(holder, 7)` stays 1. The marker stays 0.

**Provenance.** Shieldify recommended either burning `msg.sender` or gating `burnObject` with `onlyCraftLogic` ([Shieldify PHI Material](https://github.com/solodit/solodit_content/blob/main/reports/Shieldify/2023-07-27-PHIMaterial.md)). The team shipped a craft-logic whitelist: `onlyBurnWhitelist`, constructor pins for CraftLogic and UGCCraftLogic, and removal of `burnBatchObject`. The public [PHIMaterial](https://github.com/PHI-LABS-INC/PHIMaterial/blob/ba8273811900b30ef10414b4ed4e7a1216cb1ebb/src/object/MaterialObject.sol) first commit already contains that `MaterialObject`. This PoC has no CraftLogic and deploys `MaterialObject` with no constructor args; the attacker is the deployer, so the patch takes a `craftLogic` constructor argument and Exploit passes `address(0xC0A7)`, which is not the attacker. `burnBatchObject` is kept and given the same modifier so the batch path is closed. The Remediation section above says the team applied the report's recommendation; the shipped change is the whitelist, not `msg.sender == from`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material.sol](patch/src/test/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material.sol); [test/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material_patch.sol](test/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stranger_burns_holders_object` (control, original code) | PASS: `ownerOf(7)` became `address(0)`; holder balance 0; burned 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `UnauthorizedCaller`; after a fresh mint the stranger burn still reverts; holder still owns object 7 with balance 1 |
| `test_patched_craftLogicCanBurn` (craft logic still burns) | PASS: the pinned craft-logic address burns object 7 and batch-burns object 8; a stranger cannot burn object 9 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `MaterialObject`. "Go to the fix" stops on the `onlyBurnWhitelist` check that reverts with `UnauthorizedCaller`.

## How to reproduce

```bash
cd 43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material.md
- Shieldify report: https://github.com/solodit/solodit_content/blob/main/reports/Shieldify/2023-07-27-PHIMaterial.md
