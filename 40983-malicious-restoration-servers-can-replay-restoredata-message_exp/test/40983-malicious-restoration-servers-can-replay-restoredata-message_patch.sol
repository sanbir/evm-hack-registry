// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RestorationDesk records
// the signed digest and rejects a second use. Everything else is the vulnerable
// file, including Exploit.run.
import "../patch/src/test/40983-malicious-restoration-servers-can-replay-restoredata-message.sol";

// Patch verification for finding 40983 (RestoreData accepted twice).
// The control (the second restore pays on the original code) is the PoC's own test,
// test/40983-malicious-restoration-servers-can-replay-restoredata-message_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40983PatchTest is Test {
    address internal constant USER = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    uint256 internal constant USER_KEY = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;
    bytes32 internal constant R = 0x6d664fe8c1b2a589b2a342cf747fe9c374116ecf5011466b9467bd68d432901e;
    bytes32 internal constant S = 0x76110b80b3e36b3b24d005da2b44d41210b51cc1b9f0bac39ff35a5e19bc0732;
    uint8 internal constant V = 27;

    /// Same run, patched desk: the second restore reverts, so nothing stays paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e)), 0, "server starts empty");
        assertEq(e.token().balanceOf(address(e.desk())), 0, "desk starts empty");
        assertEq(e.desk().credit(e.USER()), 0, "no credit yet");

        vm.expectRevert(bytes("replay"));
        e.run();

        assertEq(e.token().balanceOf(address(e)), 0, "server still empty");
        assertEq(e.token().balanceOf(address(e.desk())), 0, "desk still empty");
        assertEq(e.desk().credit(e.USER()), 0, "credit unchanged");
        assertEq(e.firstMoved(), 0, "first move rolled back");
        assertEq(e.secondMoved(), 0, "second move never recorded");
        console2.log("patched server balance", e.token().balanceOf(address(e)));
        console2.log("patched credit", e.desk().credit(e.USER()));
    }

    /// The first restore of 100 still pays. The same digest reverts. A different
    /// signed amount is a new digest and pays once.
    function test_patched_firstRestorePaysOnce() public {
        MoveToken token = new MoveToken();
        RestorationDesk desk = new RestorationDesk(token);
        token.mint(address(desk), 200);
        desk.creditAccount(USER, 200);
        bytes memory sig100 = abi.encodePacked(R, S, V);

        desk.restore(USER, 100, sig100);
        assertEq(desk.credit(USER), 100, "first debit");
        assertEq(token.balanceOf(address(this)), 100, "first payment");
        assertTrue(desk.used(keccak256(abi.encode(USER, uint256(100)))), "digest recorded");

        vm.expectRevert(bytes("replay"));
        desk.restore(USER, 100, sig100);
        assertEq(desk.credit(USER), 100, "replay did not debit");
        assertEq(token.balanceOf(address(this)), 100, "replay did not pay");

        bytes32 hash50 = keccak256(abi.encode(USER, uint256(50)));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER_KEY, hash50);
        desk.restore(USER, 50, abi.encodePacked(r, s, v));
        assertEq(desk.credit(USER), 50, "distinct request debited 50");
        assertEq(token.balanceOf(address(this)), 150, "server holds 150");
        assertEq(token.balanceOf(address(desk)), 50, "desk keeps 50");
        console2.log("honest credit left", desk.credit(USER));
        console2.log("honest paid", token.balanceOf(address(this)));
    }
}
