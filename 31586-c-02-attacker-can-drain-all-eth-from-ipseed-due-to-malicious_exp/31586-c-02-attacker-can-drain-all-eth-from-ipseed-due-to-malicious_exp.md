# Catalyst IPSeed — a caller-supplied curve drains the ETH pool

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Catalyst (Molecule IPSeed) |
| **Finding** | Pashov Audit Group C-02, AuditVault 31586 |
| **Vulnerable code** | `IPSeed.spawn`, `IPSeed.getSellPrice` |
| **Harm** | 10 ETH taken from the shared pool; the honest buyer's exit reverts and their token stays stuck |
| **Chain** | local synthetic |

## TL;DR

`spawn` is public. The caller passes any `IIPSeedCurve`, and that address is written into `tokenMeta` with no whitelist. `getBuyPrice` and `getSellPrice` trust whatever that contract returns. An attacker spawns a second token whose curve buys at 0 and sells at the contract's whole ETH balance. They mint one token for free and `burn` pays them the 10 ETH an honest lab just deposited. The lab's later exit still quotes 10 ETH, the transfer reverts, and the lab token is still in the buyer's wallet.

## The vulnerable code

```solidity
function spawn(
    uint256 tokenId,
    string calldata name,
    string calldata symbol,
    string calldata projectId,
    IIPSeedCurve curve,
    bytes32 curveParameters,
    address sourcer
) public {
    if (tokenId != computeTokenId(_msgSender(), projectId)) {
        revert InvalidTokenId();
    }
    if (bytes(tokenMeta[tokenId].projectId).length > 0) {
        revert TokenAlreadyExists();
    }

    // @> VULN: the caller-supplied curve is stored with no whitelist
    Metadata memory newMetadata = Metadata(sourcer, sourcer, name, symbol, projectId, curve, curveParameters);
    tokenMeta[tokenId] = newMetadata;
}

function getSellPrice(uint256 tokenId, uint256 sell)
    public
    view
    returns (uint256 gross, uint256 net, uint256 protocolFee, uint256 sourcerFee)
{
    // @> VULN: the sell quote is taken from the untrusted curve and paid in ETH
    gross = tokenMeta[tokenId].priceCurve.getSellPrice(
        totalSupply(tokenId), sell, tokenMeta[tokenId].curveParameters
    );
    (protocolFee, sourcerFee) = computeFees(gross);
    net = gross - protocolFee - sourcerFee;
}
```

The report's fix is to accept only a whitelisted `IIPSeedCurve`. The control does that. The malicious `spawn` reverts, and the honest buyer can sell the token back for the same 10 ETH.

## Root cause

Price is not computed by IPSeed. It is an external call to an address the token's creator chose. Buy and sell then move ETH against that number, and every token draws on the same contract balance. A curve the protocol did not deploy can report 0 on the way in and the entire balance on the way out. The token-id check only ties the id to `msg.sender`. It does not constrain the curve.

## Preconditions

Anyone can call `spawn` for a token id derived from their own address. The contract already holds ETH from another token. Fees in this reduction are 0, so the quoted sell price is paid in full. A non-zero fee would pay the attacker the balance minus the fee. It would not stop the drain.

## Attack walkthrough

1. An honest buyer holds 10 ETH and spawns a lab token on the published curve, which charges 10 ETH per token.
2. The buyer mints one token. IPSeed's balance is 10 ETH.
3. The attacker spawns a different token id and passes their own curve.
4. That curve's buy price is 0. The attacker mints one token and sends no ETH. The pool is still 10 ETH.
5. The attacker burns the token. `getSellPrice` asks the attacker's curve, which returns `msg.sender.balance`, the full 10 ETH.
6. `burn` sends 10 ETH to the attacker. IPSeed's balance is 0.
7. The buyer calls `exit`. The honest curve still quotes 10 ETH, the transfer reverts, and the buyer still holds the token.

The control whitelists the published curve. The attacker's `spawn` reverts with `UntrustedCurve`. The buyer then sells and receives the 10 ETH back.

## Diagrams

```mermaid
flowchart TD
    A["Honest buyer spawns a lab on the published curve"] --> B["Buyer pays 10 ETH and receives 1 token"]
    B --> C["Attacker spawns a second token with their own curve"]
    C --> D["Evil buy price is 0 so the mint pulls no ETH"]
    D --> E["VULN: sell price is the curve's number, the whole pool"]
    E --> F["IPSeed sends 10 ETH to the attacker"]
    F --> G["Honest exit quotes 10 ETH, the transfer reverts, the token stays"]
```

## Impact

The attacker holds the 10 ETH that the honest buyer deposited. The buyer's token balance is still 1, and a later exit cannot pay the quoted 10 ETH because the pool is empty. The same curve can quote any larger balance that other labs have already deposited. The attacker does not need an admin key. `spawn` is public, and the token id only has to match the caller.

## Remediation

Reject curves that are not on a protocol whitelist before writing `tokenMeta`. Also cap a sale at the ETH that token actually brought in, so one curve cannot spend another token's deposits.

## Fix

**Pay each sale only from the ETH its own token brought in.** IPSeed gets a per-token
`reserves` balance, appended after the existing state: `mint` adds the curve's buy price to it,
and `burn` reverts with `exceeds token reserve` when the curve's sell quote is larger, then
deducts the sale. Nothing else changes: the curves, `spawn`, the price views and the external
functions are as before (plus the public `reserves` getter).

```diff
     function mint(uint256 tokenId, uint256 amount) external payable {
-        (uint256 gross,,,) = getBuyPrice(tokenId, amount);
+        (uint256 gross, uint256 net,,) = getBuyPrice(tokenId, amount);
         require(msg.value >= gross, "underpaid");
         balanceOf[tokenId][msg.sender] += amount;
         _totalSupply[tokenId] += amount;
+        reserves[tokenId] += net; // FIX: the ETH this token's buyers paid into its curve
         uint256 refund = msg.value - gross;
@@
     function burn(address account, uint256 tokenId, uint256 amount) public {
         require(account == msg.sender, "not holder");
-        (, uint256 net,,) = getSellPrice(tokenId, amount);
+        (uint256 gross, uint256 net,,) = getSellPrice(tokenId, amount);
+        require(gross <= reserves[tokenId], "exceeds token reserve"); // FIX: a sale is paid only from this token's own reserve
+        reserves[tokenId] -= gross;
         balanceOf[tokenId][account] -= amount;
         _totalSupply[tokenId] -= amount;
         (bool ok,) = account.call{value: net}("");
@@
     receive() external payable {}
+
+    mapping(uint256 => uint256) public reserves; // FIX: per-token ETH reserve (appended; storage layout unchanged)
 }
```

**Why it stops the exploit.** The attacker's curve still quotes the whole 10 ETH balance on the
sell, but that ETH is booked to the lab token's reserve. The evil token was minted for 0 ETH, so
its reserve is 0 and `burn` reverts with `exceeds token reserve`. The revert rolls back the whole
`run()`: the attacker gets 0 ETH and the buyer keeps their 10 ETH. Run step by step, the free mint
still succeeds, its sale reverts, and the buyer's `exit` then pays back the full 10 ETH.

**Provenance.** Pashov Audit Group recommends accepting only whitelisted `IIPSeedCurve`
implementations ([report, C-02](https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review.md)).
The report lists a fixes-review commit (`0dc2ee3`) in `moleculeprotocol/desci-ecosystem`, but that
repository is not public, so the shipped change could not be checked. In this reduction the
`Exploit` contract deploys IPSeed and both curves, so a deployer-curated whitelist would make the
attacker its curator, and admitting the published curve would mean editing the exploit. The patch
therefore applies the second half of the Remediation above, which holds in this model: sales are
capped at the ETH each token brought in, so an untrusted curve cannot reach other tokens'
deposits. It does not stop a creator's curve from mispricing its own token for that token's own
buyers; the recommended whitelist also covers that and belongs on top of this cap in a real
deployment.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious.sol](patch/src/test/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious.sol);
[test/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious_patch.sol](test/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_malicious_curve_drains_pool` (control, original code) | PASS: attacker takes the 10 ETH deposit, IPSeed is empty, the buyer still holds the token |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `exceeds token reserve`; attacker 0 ETH, buyer keeps 10 ETH |
| `test_patched_maliciousCurveCannotSpendOtherDeposits` (same steps, one at a time) | PASS: free mint works, the 10 ETH sell quote reverts, the buyer then sells back for 10 ETH |
| `test_patched_honestBuyAndSellStillWork` (functionality) | PASS: two holders buy 3 tokens for 30 ETH (5 ETH overpayment refunded) and sell them back for 30 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed IPSeed. "Go to the fix" stops on the reserve check in `burn` that
now reverts.

## How to reproduce

```bash
cd 31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review.md
- Reviewed tree: https://github.com/moleculeprotocol/desci-ecosystem/tree/e7980268004251020b47ba450c3c684dc0f38247
