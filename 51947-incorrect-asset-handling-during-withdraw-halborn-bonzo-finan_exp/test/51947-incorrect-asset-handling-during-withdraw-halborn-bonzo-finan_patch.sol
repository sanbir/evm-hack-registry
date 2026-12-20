// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WHBAR withdraw burns
// the underlying to msg.sender, then unwraps that amount to `to`, as Bonzo
// shipped in commit 9f29c68. Everything else is byte-for-byte the vulnerable
// file, including LendingPoolFixed and the Exploit run.
import "../patch/src/test/51947-incorrect-asset-handling-during-withdraw-halborn-bonzo-finan.sol";

// Patch verification for finding 51947 (WHBAR withdraw pays `to` twice).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51947-incorrect-asset-handling-during-withdraw-halborn-bonzo-finan_exp.sol.
//
// Run offline: forge test --offline -vv
contract WhbarWithdrawPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched pool: the burn pays the caller, the unwrap consumes
    /// that WHBAR, and the sink receives only 100 HBAR. The caller keeps the
    /// 100 ether of wallet WHBAR the original path pulled.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        exp.run();

        assertEq(exp.whbar().balanceOf(SINK), 0, "recipient got no extra WHBAR");
        assertEq(exp.hbar().balanceOf(SINK), 100 ether, "recipient got one unwrap");
        assertEq(exp.whbar().balanceOf(address(exp)), 100 ether, "caller wallet WHBAR untouched");
        assertEq(exp.pool().aBalance(address(exp)), 0, "aToken balance was burned");
        assertEq(exp.whbar().balanceOf(address(exp.pool())), 100 ether, "pool WHBAR reserve restored after unwrap");

        console2.log("patched sink WHBAR", exp.whbar().balanceOf(SINK));
        console2.log("patched sink HBAR", exp.hbar().balanceOf(SINK));
        console2.log("patched caller WHBAR", exp.whbar().balanceOf(address(exp)));
    }

    /// An honest withdraw to another address still burns the aToken, pays the
    /// recipient 100 HBAR, and leaves the caller's wallet WHBAR at 100 ether.
    function test_patched_withdrawToOtherPaysHbarOnce() public {
        ERC20Mini whbar = new ERC20Mini("WHBAR");
        ERC20Mini hbar = new ERC20Mini("HBAR");
        LendingPool pool = new LendingPool(whbar, hbar);
        whbar.mint(address(pool), 100 ether);
        hbar.mint(address(pool), 100 ether);
        whbar.mint(address(this), 100 ether);
        whbar.approve(address(pool), 100 ether);
        pool.bootstrap(address(this), 100 ether);

        pool.withdraw(100 ether, SINK);

        assertEq(whbar.balanceOf(SINK), 0, "recipient is not paid in WHBAR");
        assertEq(hbar.balanceOf(SINK), 100 ether, "recipient gets one unwrap");
        assertEq(whbar.balanceOf(address(this)), 100 ether, "caller wallet is untouched");
        assertEq(pool.aBalance(address(this)), 0, "aToken burned");
        assertEq(whbar.balanceOf(address(pool)), 100 ether, "pool holds the unwrapped WHBAR");
        assertEq(hbar.balanceOf(address(pool)), 0, "pool HBAR inventory paid out");
    }
}
