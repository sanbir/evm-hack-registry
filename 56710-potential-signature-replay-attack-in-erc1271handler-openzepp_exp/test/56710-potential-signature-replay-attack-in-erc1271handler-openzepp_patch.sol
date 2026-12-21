// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched Playground contracts: ERC1271Handler.isValidSignature binds the
// consumer digest to block.chainid and address(this) before recovering the
// owner. Everything else matches the original synthetic file.
import "../patch/src/test/56710-potential-signature-replay-attack-in-erc1271handler-openzepp.sol";

// Patch verification for finding 56710 (ERC1271Handler signature replay).
// The control (one owner signature drains a second account on the original
// code) is the PoC's own tests in
// test/56710-potential-signature-replay-attack-in-erc1271handler-openzepp_exp.sol.
//
// Run offline: forge test --offline -vv
contract SignatureReplay_56710_PatchTest is Test {
  bytes4 internal constant MAGIC = 0x1626ba7e;

  uint256 internal ownerKey = 0xA11CE;
  address internal owner;
  address internal attacker = address(0x1111111111111111111111111111111111111111);

  function setUp() public {
    owner = vm.addr(ownerKey);
  }

  function _boundHash(address account, bytes32 hash) internal view returns (bytes32) {
    return keccak256(abi.encode(block.chainid, account, hash));
  }

  /// Same Exploit, same run(): the hardcoded signature is over the raw order
  /// hash, so account A rejects it and the vault reverts. Account B keeps 1e18.
  function test_patched_exploitBlocked() public {
    Exploit exploit = new Exploit();
    SignatureGatedVault vault = exploit.vault();
    PayToken token = exploit.token();
    TestSsoAccount accountA = exploit.accountA();
    TestSsoAccount accountB = exploit.accountB();

    assertEq(vault.balanceOf(address(accountA)), 1 ether, "setup: A holds 1e18");
    assertEq(vault.balanceOf(address(accountB)), 1 ether, "setup: B holds 1e18");
    assertEq(token.balanceOf(attacker), 0, "setup: attacker unpaid");

    vm.expectRevert(bytes("vault: bad sig"));
    exploit.run();

    assertEq(vault.balanceOf(address(accountA)), 1 ether, "A keeps its 1e18");
    assertEq(vault.balanceOf(address(accountB)), 1 ether, "B keeps its 1e18");
    assertEq(token.balanceOf(attacker), 0, "attacker received nothing");
  }

  /// Honest owner flow: a signature over the bound digest pays from account A,
  /// the same signature is rejected by account B, and a chain-1 signature is
  /// rejected after the chain id changes.
  function test_patched_boundSignaturePaysOnlyThisAccount() public {
    PayToken token = new PayToken();
    SignatureGatedVault vault = new SignatureGatedVault(token);
    TestSsoAccount accountA = new TestSsoAccount();
    TestSsoAccount accountB = new TestSsoAccount();
    accountA.initOwner(owner);
    accountB.initOwner(owner);
    vault.credit(address(accountA), 1 ether);
    vault.credit(address(accountB), 1 ether);

    bytes32 orderHash = vault.orderHashOf(attacker, 1 ether, 0);
    (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, _boundHash(address(accountA), orderHash));
    bytes memory sig = abi.encodePacked(r, s, v);

    assertEq(accountA.isValidSignature(orderHash, sig), MAGIC, "A accepts the bound signature");
    assertEq(accountB.isValidSignature(orderHash, sig), bytes4(0), "B rejects A's bound signature");

    vault.withdraw(address(accountA), attacker, 1 ether, 0, sig);
    assertEq(vault.balanceOf(address(accountA)), 0, "A paid the authorized 1e18");
    assertEq(vault.balanceOf(address(accountB)), 1 ether, "B still holds 1e18");
    assertEq(token.balanceOf(attacker), 1 ether, "payee received the authorized 1e18");

    vm.expectRevert(bytes("vault: bad sig"));
    vault.withdraw(address(accountB), attacker, 1 ether, 0, sig);
    assertEq(vault.balanceOf(address(accountB)), 1 ether, "replay against B did not pay");

    vm.chainId(137);
    assertEq(accountA.isValidSignature(orderHash, sig), bytes4(0), "chain-1 signature rejected on chain 137");
  }
}
