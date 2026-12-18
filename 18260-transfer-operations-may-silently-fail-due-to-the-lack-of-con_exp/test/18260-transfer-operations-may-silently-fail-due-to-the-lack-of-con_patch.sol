// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Transfers.safeTransfer and
// Transfers.safeTransferFrom require `token.code.length > 0` before the low-level call, the
// contract existence check Trail of Bits recommended (TOB-PTV-1). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the swap it performs.
import "../patch/src/test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con.sol";

/// An ERC20-style output token with `transfer` (the PoC's MockToken only has
/// `transferFrom`), used to show an honest swap still pays out.
contract OutToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

// Patch verification for finding 18260 (silent transfer to a token address with no code).
// The control (the swap takes the input and pays nothing on the original code) is the PoC's
// own test, test/18260-transfer-operations-may-silently-fail-due-to-the-lack-of-con_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18260PatchTest is Test {
    address internal constant NO_CODE = address(0xBEEF);

    /// Same attack, patched library: the output transfer to 0xBEEF reverts, so the whole
    /// swap (and the input transfer before it) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("Token has no code"));
        exploit.run();

        // The same swap, step by step, so the balances can be checked after the revert.
        MockToken input = new MockToken();
        Pool pool = new Pool();
        input.mint(address(this), 1000);
        assertEq(NO_CODE.code.length, 0, "setup: output address has no code");

        vm.expectRevert(bytes("Token has no code"));
        pool.swap(address(input), NO_CODE, 1000);

        // The swapper keeps the 1000 input tokens; the pool took nothing.
        assertEq(input.balanceOf(address(this)), 1000, "swapper keeps input");
        assertEq(input.balanceOf(address(pool)), 0, "pool took nothing");
        emit log_named_uint("swapper input after blocked swap", input.balanceOf(address(this)));
    }

    /// The patched pool still swaps between two deployed tokens, and an input token with
    /// no code is refused too (safeTransferFrom has the same check).
    function test_patched_swapBetweenDeployedTokensWorks() public {
        MockToken input = new MockToken();
        OutToken output = new OutToken();
        Pool pool = new Pool();
        input.mint(address(this), 1000);
        output.mint(address(pool), 1000);

        pool.swap(address(input), address(output), 1000);

        assertEq(input.balanceOf(address(this)), 0, "input paid");
        assertEq(input.balanceOf(address(pool)), 1000, "pool received input");
        assertEq(output.balanceOf(address(this)), 1000, "swapper received output");
        assertEq(output.balanceOf(address(pool)), 0, "pool paid output");

        // Input token address with no code: safeTransferFrom now reverts instead of
        // pretending the pool was paid, so no output leaves the pool for free.
        output.mint(address(pool), 500);
        vm.expectRevert(bytes("Token has no code"));
        pool.swap(NO_CODE, address(output), 500);
        assertEq(output.balanceOf(address(pool)), 500, "pool keeps output");
    }
}
