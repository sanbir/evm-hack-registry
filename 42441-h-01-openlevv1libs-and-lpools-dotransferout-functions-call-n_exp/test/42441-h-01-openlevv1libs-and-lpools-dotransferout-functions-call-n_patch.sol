// SPDX-License-Identifier: MIT
pragma solidity 0.7.6;
pragma experimental ABIEncoderV2;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LPool.doTransferOut
// pays WETH-pool recipients with a checked call, the fix OpenLeverage shipped in
// commit e1993a6. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n.sol";

// Patch verification for finding 42441 (LPool.doTransferOut uses payable.transfer).
// The control (the contract lender's redeem reverts on the original code) is the
// PoC's own test, test/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42441PatchTest is Test {
    /// Same attack, patched LPool: the contract lender's redeem succeeds, so the
    /// exploit's require(!ok) fails and the 1 ETH is not frozen.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        WETH weth = exploit.weth();
        address pool = exploit.pool();
        CheapLender cheap = exploit.cheap();
        ContractLender hungry = exploit.hungry();

        vm.expectRevert(bytes("redeem should revert for a >2300-gas contract lender"));
        exploit.run{value: 2 ether}();

        // run() rolled back. Replay the same mint/redeem path on the patched pool
        // and assert the contract lender recovers its 1 ETH.
        cheap.depositEth{value: 1 ether}(pool);
        hungry.depositEth{value: 1 ether}(pool);
        cheap.redeemAll(pool);

        bool ok = hungry.tryRedeemAll(pool);
        assertTrue(ok, "patched redeem must succeed for a >2300-gas contract lender");
        assertEq(address(hungry).balance, 1 ether, "hungry lender withdrew its full 1 ETH");
        assertEq(hungry.received(), 1 ether, "hungry lender's receive ran");
        assertEq(ILPool(pool).balanceOf(address(hungry)), 0, "hungry holds no leftover lTokens");
        assertEq(weth.balanceOf(pool), 0, "pool holds no frozen WETH");
        assertEq(address(cheap).balance, 1 ether, "cheap lender still withdrew its 1 ETH");
    }

    /// Honest users still mint and redeem: both an empty-receive contract and a
    /// contract whose receive does an SSTORE get their ETH back.
    function test_patched_contractLenderCanRedeem() public {
        WETH weth = new WETH();
        MockController controller = new MockController();
        LPool impl = new LPool();
        LPoolDelegator delegator = new LPoolDelegator();
        delegator.initialize(
            address(weth),
            true,
            address(controller),
            0,
            0,
            0,
            0,
            1e18,
            "OpenLeverage ETH",
            "lETH",
            18,
            payable(address(this)),
            address(impl)
        );
        address pool = address(delegator);

        CheapLender cheap = new CheapLender();
        ContractLender hungry = new ContractLender();

        cheap.depositEth{value: 1 ether}(pool);
        hungry.depositEth{value: 1 ether}(pool);
        assertEq(weth.balanceOf(pool), 2 ether, "pool holds both deposits");
        assertEq(ILPool(pool).balanceOf(address(cheap)), 1e18, "cheap minted");
        assertEq(ILPool(pool).balanceOf(address(hungry)), 1e18, "hungry minted");

        cheap.redeemAll(pool);
        bool ok = hungry.tryRedeemAll(pool);
        assertTrue(ok, "contract lender redeem");
        assertEq(address(cheap).balance, 1 ether, "cheap redeemed");
        assertEq(address(hungry).balance, 1 ether, "hungry redeemed");
        assertEq(hungry.received(), 1 ether, "hungry receive ran");
        assertEq(ILPool(pool).balanceOf(address(cheap)), 0, "cheap burned lTokens");
        assertEq(ILPool(pool).balanceOf(address(hungry)), 0, "hungry burned lTokens");
        assertEq(weth.balanceOf(pool), 0, "pool empty after both redeems");
    }
}
