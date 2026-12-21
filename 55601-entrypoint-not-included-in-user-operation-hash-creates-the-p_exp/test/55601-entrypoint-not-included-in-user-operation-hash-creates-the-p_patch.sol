// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PACKED_USER_OP_TYPEHASH
// and getPackedUserOperationHash now include the EntryPoint, as MetaMask shipped
// in delegation-framework commit 1f91637. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/55601-entrypoint-not-included-in-user-operation-hash-creates-the-p.sol";

// Patch verification for finding 55601 (userOp hash omits the EntryPoint).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55601-entrypoint-not-included-in-user-operation-hash-creates-the-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55601PatchTest is Test {
    uint256 internal constant ALICE_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function setUp() public {
        vm.chainId(1);
    }

    /// Same attack, patched account: the stored signature was made over the digest
    /// that omitted the EntryPoint, so the first handleOps reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.account())), Op.PAYMENT * 2, "setup: account holds 2 DGUSD");
        assertEq(e.token().balanceOf(Op.BOB), 0, "setup: Bob unpaid");

        vm.expectRevert(bytes("sig"));
        e.run();

        console2.log("bobBalance", e.token().balanceOf(Op.BOB));
        console2.log("accountLeft", e.token().balanceOf(address(e.account())));
        console2.log("paidOnA", e.paidOnA());
        console2.log("replayed", e.replayed());

        assertEq(e.token().balanceOf(Op.BOB), 0, "Bob was paid");
        assertEq(e.token().balanceOf(address(e.account())), Op.PAYMENT * 2, "account was debited");
        assertEq(e.paidOnA(), 0, "first payment recorded");
        assertEq(e.replayed(), 0, "replay recorded");
        assertEq(e.entryA().nonces(Op.ACCOUNT), 0, "EntryPoint A nonce consumed");
        assertEq(e.entryB().nonces(Op.ACCOUNT), 0, "EntryPoint B nonce consumed");
    }

    /// An honest userOp signed for EntryPoint A still pays Bob once. The same
    /// signature cannot be replayed on EntryPoint B.
    function test_patched_signedUserOpPaysOnceOnItsEntryPoint() public {
        DGUSD token = new DGUSD();
        DeleGatorCore account = new DeleGatorCore(token);
        token.mint(address(account), Op.PAYMENT * 2);
        EntryPoint a = new EntryPoint(IDeleGator(address(account)));
        EntryPoint b = new EntryPoint(IDeleGator(address(account)));

        Exploit helper = new Exploit();
        PackedUserOperation memory op = helper.userOp();
        bytes32 digest = account.getPackedUserOperationTypedDataHash(op, address(a));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_PK, digest);
        op.signature = abi.encodePacked(r, s, v);

        a.handleOps(op);
        console2.log("bobAfterA", token.balanceOf(Op.BOB));
        console2.log("accountAfterA", token.balanceOf(address(account)));
        assertEq(token.balanceOf(Op.BOB), Op.PAYMENT, "authorized payment missing");
        assertEq(token.balanceOf(address(account)), Op.PAYMENT, "account not debited once");
        assertEq(a.nonces(Op.ACCOUNT), 1, "EntryPoint A nonce");

        vm.expectRevert(bytes("sig"));
        b.handleOps(op);

        assertEq(token.balanceOf(Op.BOB), Op.PAYMENT, "replay moved funds");
        assertEq(token.balanceOf(address(account)), Op.PAYMENT, "replay debited the account");
        assertEq(b.nonces(Op.ACCOUNT), 0, "reverted replay consumed a nonce");
    }
}
