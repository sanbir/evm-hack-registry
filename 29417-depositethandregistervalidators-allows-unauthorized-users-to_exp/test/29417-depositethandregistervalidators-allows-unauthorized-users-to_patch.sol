// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): depositEthAndRegisterValidators
// first calls _checkTokenAmount, which caps tokenAmount at MAX_SSV per deposited validator,
// as P2P shipped in p2p-ssv-proxy commit 67086f6. Everything else is the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/29417-depositethandregistervalidators-allows-unauthorized-users-to.sol";

// Patch verification for finding 29417 (uncapped tokenAmount in depositEthAndRegisterValidators).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/29417-depositethandregistervalidators-allows-unauthorized-users-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding29417PatchTest is Test {
    uint256 constant RESERVE = 1_000_000;

    /// Same attack, patched factory: the 1000000 SSV request is rejected before the beacon
    /// deposit, so the factory keeps its reserve and no proxy or deposit is created.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SsvToken ssv = e.ssv();
        DepositContract beacon = e.beacon();
        P2pSsvProxyFactory factory = e.factory();
        assertEq(ssv.balanceOf(address(factory)), RESERVE, "setup: reserve");

        vm.deal(address(this), 32 ether);
        vm.expectRevert(
            abi.encodeWithSelector(P2pSsvProxyFactory.P2pSsvProxyFactory__TokenAmountTooHigh.selector, RESERVE, 1000)
        );
        e.run{value: 32 ether}();

        assertEq(ssv.balanceOf(address(factory)), RESERVE, "factory keeps the whole reserve");
        assertEq(e.drained(), 0, "nothing moved to a proxy");
        assertEq(address(e.proxy()), address(0), "no proxy created");
        assertEq(beacon.locked(address(e)), 0, "no beacon deposit");
        assertEq(address(this).balance, 32 ether, "caller keeps the 32 ETH");
        console2.log("patched factory ssv", ssv.balanceOf(address(factory)));
    }

    /// An honest client still registers: 32 ETH plus up to 1000 SSV for its one validator.
    /// The proxy gets exactly the requested amount and the rest stays in the factory.
    function test_patched_honestDepositStillRegisters() public {
        SsvToken ssv = new SsvToken();
        DepositContract beacon = new DepositContract();
        P2pSsvProxyFactory factory = new P2pSsvProxyFactory(ssv, beacon, address(0x0B0), 1);
        ssv.mint(address(factory), RESERVE);

        P2pSsvProxyFactory.SsvOperator[] memory ops = new P2pSsvProxyFactory.SsvOperator[](1);
        ops[0] = P2pSsvProxyFactory.SsvOperator({owner: address(0x0B0), id: 1});
        P2pSsvProxyFactory.SsvPayload memory payload =
            P2pSsvProxyFactory.SsvPayload({ssvOperators: ops, tokenAmount: 1000});

        address client = makeAddr("client");
        vm.deal(client, 32 ether);
        vm.prank(client);
        address proxy = factory.depositEthAndRegisterValidators{value: 32 ether}(client, payload);

        assertEq(P2pSsvProxy(proxy).client(), client, "proxy client");
        assertEq(ssv.balanceOf(proxy), 1000, "proxy funded with the requested 1000 SSV");
        assertEq(ssv.balanceOf(address(factory)), 999_000, "factory keeps the rest");
        assertEq(beacon.locked(client), 32 ether, "beacon deposit under the client's credentials");
        console2.log("honest proxy ssv", ssv.balanceOf(proxy));
        console2.log("factory left", ssv.balanceOf(address(factory)));
    }

    /// One SSV over the per-validator cap is rejected; nothing is deposited or transferred.
    function test_patched_capIsPerValidator() public {
        SsvToken ssv = new SsvToken();
        DepositContract beacon = new DepositContract();
        P2pSsvProxyFactory factory = new P2pSsvProxyFactory(ssv, beacon, address(0x0B0), 1);
        ssv.mint(address(factory), RESERVE);

        P2pSsvProxyFactory.SsvOperator[] memory ops = new P2pSsvProxyFactory.SsvOperator[](1);
        ops[0] = P2pSsvProxyFactory.SsvOperator({owner: address(0x0B0), id: 1});
        P2pSsvProxyFactory.SsvPayload memory payload =
            P2pSsvProxyFactory.SsvPayload({ssvOperators: ops, tokenAmount: 1001});

        vm.deal(address(this), 32 ether);
        vm.expectRevert(
            abi.encodeWithSelector(P2pSsvProxyFactory.P2pSsvProxyFactory__TokenAmountTooHigh.selector, 1001, 1000)
        );
        factory.depositEthAndRegisterValidators{value: 32 ether}(address(this), payload);
        assertEq(ssv.balanceOf(address(factory)), RESERVE, "reserve untouched");
        assertEq(beacon.locked(address(this)), 0, "no deposit");
    }
}
