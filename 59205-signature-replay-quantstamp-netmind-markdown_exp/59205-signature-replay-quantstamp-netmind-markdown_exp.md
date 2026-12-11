# NetMind: one distribution signature pays the GPU provider twice

> **Vulnerability classes:** vuln/auth/signature-replay

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59205-signature-replay-quantstamp-netmind-markdown.md -->
<!-- date: 2024-04 -->


Bob deposits 10 NMT. An authorized signer signs one distribution: payment id 1, the GPU provider, 2 NMT GPU fee, 1 NMT platform fee, expiry `2000000000`. The digest is `keccak256(abi.encode(...))` and is never marked used. The same 65-byte signature, precomputed offline, is submitted a second time. The GPU provider ends with 4 NMT and `feeTo` with 2 NMT. Only 2 NMT and 1 NMT were authorized. The second use moved another 3 NMT.

```solidity
require(signer == authorizedSigner, "sig");
p.distributed += gpuFee + platFee; // @> VULN: digest is not consumed
token.transfer(gpu, gpuFee);
token.transfer(feeTo, platFee);
```

## Diagrams

```mermaid
flowchart TD
    A["Bob deposits 10 NMT"] --> B["Signer signs one distribution of 2 plus 1 NMT"]
    B --> C["First distribute pays 2 NMT to the GPU provider and 1 NMT to feeTo"]
    C --> D["The same signature is submitted again"]
    D --> E["ecrecover still returns the authorized signer"]
    E --> F["Second use moves another 2 NMT to the GPU provider and 1 NMT to feeTo"]
    F --> G["GPU provider holds 4 NMT and 4 NMT remains of the deposit"]
```

## Impact

GPU provider balance is 4 NMT. `feeTo` balance is 2 NMT. `distributed` is 6 NMT. The payment contract still holds 4 NMT. The fixed contract stores the digest and the second call reverts, leaving the GPU provider at 2 NMT and `feeTo` at 1 NMT.

## Fix

**Mark each distribution digest as used and reject it a second time.** `Payment` gets a
`used` mapping, appended after `payments`. After the signature check, `distribute()` reverts
with `replay` if the digest was already executed, and otherwise records it before paying out.
The digest format, the signature check and the external interface are unchanged (one extra
public getter, `used`). This is the fix NetMind shipped after the
[Quantstamp audit](https://certificate.quantstamp.com/full/net-mind/e7dfdc3c-7589-4fc8-b3d8-4872c783a735/index.html).

```diff
     mapping(uint256 => Pay) public payments;
-
+    mapping(bytes32 => bool) public used; // FIX: distribution digests already executed
     constructor(NMT _token, address _signer, address _feeTo) {
@@
         require(signer == authorizedSigner, "sig");
-        // @> VULN:
+        if (used[digest]) revert("replay"); // FIX: a signed distribution executes only once
+        used[digest] = true;
         p.distributed += gpuFee + platFee;
         token.transfer(gpu, gpuFee);
         token.transfer(feeTo, platFee);
```

**Why it stops the exploit.** The replay sends exactly the same payment id, GPU provider, fees,
expiry and signature, so it rebuilds the same digest and `ecrecover` still returns the authorized
signer. The first call stored that digest in `used`, so the second call reverts with `replay`
before `distributed` changes or any NMT moves. The GPU provider keeps the signed 2 NMT, `feeTo`
the signed 1 NMT, and the other 7 NMT of Bob's deposit stay in `Payment`. A new distribution
needs a new signature over different parameters.

**Provenance.** Quantstamp recommended a per-`paymentId` nonce in the digest. NetMind fixed it
differently, in commit `ca190112e3f1651680f8330f808100b95b11b239` (the report's Update):
`distribute()`, `agentDistribute()` and `refund()` mark the digest as used and refuse a digest
already seen. No public copy of that commit was found, so the patch implements the described fix in this PoC's
`distribute()`, the only one of the three functions the PoC models. The check is written as
`if (...) revert("replay")` rather than `require`, with the same revert data, so that the
via-IR build maps it to its own source line in the Playground.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59205-signature-replay-quantstamp-netmind-markdown.sol](patch/src/test/59205-signature-replay-quantstamp-netmind-markdown.sol);
[test/59205-signature-replay-quantstamp-netmind-markdown_patch.sol](test/59205-signature-replay-quantstamp-netmind-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_use_moves_three` (control, original code) | PASS: GPU provider 4 NMT, `feeTo` 2 NMT, `distributed` 6 NMT for 3 NMT signed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `replay`; replayed step by step, GPU provider 2 NMT, `feeTo` 1 NMT, `distributed` 3 NMT, 7 NMT left in `Payment` |
| `test_patched_distinctDistributionsStillPay` (functionality) | PASS: a second, differently signed distribution pays 3 + 1 NMT (`distributed` 7 NMT); over-budget and wrong-signer calls still revert with `funds` / `sig` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Payment`. "Go to the fix" stops on the `used[digest]` check in the
second `distribute()` call, which now reverts.

## PoC

```bash
cd 59205-signature-replay-quantstamp-netmind-markdown_exp
forge test -vv
```

