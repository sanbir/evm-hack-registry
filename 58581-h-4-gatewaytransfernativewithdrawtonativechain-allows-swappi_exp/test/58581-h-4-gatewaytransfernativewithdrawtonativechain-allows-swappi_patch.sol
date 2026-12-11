// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdrawToNativeChain requires
// the swap input to be the deposited token (fromToken == zrc20) and the swap amount to be
// the deposited amount (fromTokenAmount == amount), the checks DODO shipped in
// Skyewwww/omni-chain-contracts PR 33. Everything else is the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi.sol";

// Patch verification for finding 58581 (withdrawToNativeChain swaps arbitrary ZRC20 inventory).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi_exp.sol.
//
// Run offline: forge test --offline -vv
contract DodoArbitraryFromTokenPatchTest is Test {
    /// Same attack, patched gateway: naming the gateway's ETH as fromToken while depositing
    /// DAI is rejected, so the gateway keeps its ETH and the attacker receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 dai = e.dai();
        MockERC20 eth = e.eth();
        address gateway = address(e.gateway());
        address recv = address(e.attackerRecv());
        assertEq(eth.balanceOf(gateway), 1 ether, "setup: gateway holds 1 ETH");

        vm.expectRevert(bytes("INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH"));
        e.run();

        assertEq(eth.balanceOf(gateway), 1 ether, "gateway keeps its ETH");
        assertEq(dai.balanceOf(recv), 0, "attacker receiver got nothing");
        assertEq(dai.balanceOf(address(e.router())), 2500 ether, "router liquidity untouched");
        assertEq(dai.balanceOf(address(e)), 1 ether, "attacker keeps its 1 DAI deposit");
        assertEq(dai.balanceOf(gateway), 0, "no DAI parked on the gateway");
    }

    /// An honest swap of the deposited token still works: deposit 1 DAI, swap exactly that
    /// 1 DAI into ETH and receive the router's 1 ETH.
    function test_patched_matchedSwapStillWorks() public {
        Exploit e = new Exploit();
        MockERC20 dai = e.dai();
        MockERC20 eth = e.eth();
        GatewayTransferNative gateway = e.gateway();
        eth.mint(address(e.router()), 1 ether);
        e.router().setPrice(address(dai), address(eth), 1 ether);
        dai.mint(address(this), 1 ether);
        dai.approve(address(gateway), 1 ether);

        gateway.withdrawToNativeChain(address(dai), 1 ether, address(dai), address(eth), 1 ether, address(this));

        assertEq(eth.balanceOf(address(this)), 1 ether, "user receives 1 ETH");
        assertEq(dai.balanceOf(address(this)), 0, "user's 1 DAI was swapped");
        assertEq(eth.balanceOf(address(gateway)), 1 ether, "gateway inventory untouched");
        assertEq(dai.balanceOf(address(gateway)), 0, "nothing left on the gateway");
    }

    /// The amount check: even with the right token, a swap larger than the deposit (which
    /// would spend the gateway's own inventory of that token) is rejected.
    function test_patched_swapLargerThanDepositReverts() public {
        Exploit e = new Exploit();
        MockERC20 dai = e.dai();
        MockERC20 eth = e.eth();
        GatewayTransferNative gateway = e.gateway();
        dai.mint(address(gateway), 10 ether); // gateway already holds DAI inventory
        eth.mint(address(e.router()), 11 ether);
        e.router().setPrice(address(dai), address(eth), 1 ether);
        dai.mint(address(this), 1 ether);
        dai.approve(address(gateway), 1 ether);

        vm.expectRevert(bytes("INVALID_TOKEN_AMOUNT: AMOUNT_NOT_MATCH"));
        gateway.withdrawToNativeChain(address(dai), 1 ether, address(dai), address(eth), 11 ether, address(this));

        assertEq(dai.balanceOf(address(gateway)), 10 ether, "gateway DAI inventory intact");
        assertEq(eth.balanceOf(address(this)), 0, "no ETH paid out");
    }
}
