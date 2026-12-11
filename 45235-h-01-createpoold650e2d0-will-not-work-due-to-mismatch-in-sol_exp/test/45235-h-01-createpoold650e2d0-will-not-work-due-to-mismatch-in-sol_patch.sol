// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SeawaterAMM.createPoolD650E2D0
// takes the three arguments the Stylus entry create_pool_D650_E2_D0(pool, price, fee)
// decodes and calls that entry with them, instead of forwarding a five-argument payload.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/45235-h-01-createpoold650e2d0-will-not-work-due-to-mismatch-in-sol.sol";

// Patch verification for finding 45235 (createPoolD650E2D0 Solidity/Stylus signature mismatch).
// The control (create reverts and the 1000 tokens cannot be deposited on the original code)
// is the PoC's own test,
// test/45235-h-01-createpoold650e2d0-will-not-work-due-to-mismatch-in-sol_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45235PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched AMM: the create the exploit sends through the AMM's own
    /// createPoolD650E2D0 selector now creates the pool, so the run's check that the
    /// create reverted fails. Replaying the same calls step by step shows the pool is
    /// created and the 1000 tokens are deposited instead of staying with the caller.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        StylusPool stylus = e.stylus();
        SeawaterAMM amm = e.amm();

        vm.expectRevert(bytes("createPool did not revert"));
        e.run();
        assertFalse(e.createReverted(), "run rolled back");

        // The same calls the exploit makes, from an ordinary caller: mint, approve,
        // the same five-word create payload under the AMM's createPoolD650E2D0 selector,
        // then deposit 1000.
        token.mint(address(this), N);
        token.approve(address(amm), N);
        (bool created,) = address(amm).call(
            abi.encodeWithSelector(
                amm.createPoolD650E2D0.selector, address(token), uint256(1 << 96), uint32(3000), uint8(60), uint128(N)
            )
        );
        assertTrue(created, "create succeeds");
        assertTrue(stylus.created(), "pool exists");
        assertEq(stylus.pool(), address(token), "pool token");
        assertEq(stylus.price(), uint256(1 << 96), "price");
        assertEq(stylus.fee(), 3000, "fee");

        (bool deposited,) = address(amm).call(abi.encodeWithSelector(amm.deposit.selector, N));
        assertTrue(deposited, "deposit succeeds");
        assertEq(stylus.liquidity(), N, "1000 recorded as liquidity");
        assertEq(token.balanceOf(address(amm)), N, "amm holds 1000");
        assertEq(token.balanceOf(address(this)), 0, "nothing stuck with the caller");
        console2.log("patched pool liquidity", stylus.liquidity());
        console2.log("patched caller balance", token.balanceOf(address(this)));
    }

    /// The patched create is the three-argument call an admin makes: it stores the pool,
    /// price and fee, deposits still require a pool, and deposits after the create land.
    function test_patched_createPoolThenDeposit() public {
        MockToken token = new MockToken();
        StylusPool stylus = new StylusPool();
        SeawaterAMM amm = new SeawaterAMM(stylus, token);

        token.mint(address(this), N);
        token.approve(address(amm), N);
        vm.expectRevert(bytes("no pool"));
        amm.deposit(N);

        amm.createPoolD650E2D0(address(token), uint256(2) << 96, 500);
        assertTrue(stylus.created(), "pool created");
        assertEq(stylus.pool(), address(token), "pool token");
        assertEq(stylus.price(), uint256(2) << 96, "price");
        assertEq(stylus.fee(), 500, "fee");

        amm.deposit(400 ether);
        amm.deposit(600 ether);
        assertEq(stylus.liquidity(), N, "1000 deposited in two steps");
        assertEq(token.balanceOf(address(amm)), N, "amm holds 1000");
        assertEq(token.balanceOf(address(this)), 0, "caller deposited all");

        // The selector is the three-argument one.
        assertEq(
            amm.createPoolD650E2D0.selector,
            bytes4(keccak256("createPoolD650E2D0(address,uint256,uint32)")),
            "three-argument selector"
        );
    }
}
