// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EverclearBridge.sendMsg
// requires the intent's receiver to be the destination market, the check Malda shipped
// in malda-lending PR #103. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    Exploit,
    EverclearBridge,
    BaseBridge,
    MockRoles,
    MockFeeAdapter,
    MiniToken,
    IFeeAdapter
} from "../patch/src/test/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu.sol";

// Patch verification for finding 62723 (unchecked Everclear receiver in EverclearBridge.sendMsg).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu_exp.sol.
//
// Run offline: forge test --offline -vv
contract RebalancerUncheckedReceiverPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant MARKET = 0x00000000000000000000000000000000000A4e70;
    uint32 internal constant DST_CHAIN_ID = 8453;
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same attack, patched bridge: the receiver is not the market, so sendMsg reverts
    /// before any approval or intent is made and the extracted funds stay in the bridge.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = MiniToken(e.inputAssetAddr());
        address bridge = e.bridgeAddr();
        assertEq(token.balanceOf(bridge), AMOUNT, "setup: bridge holds extracted market funds");

        vm.expectRevert(BaseBridge.BaseBridge_AddressNotValid.selector);
        e.run();

        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(token.balanceOf(MARKET), 0, "no intent was settled");
        assertEq(token.balanceOf(bridge), AMOUNT, "bridge still holds all 1000e18");
        assertEq(token.allowance(bridge, address(e.feeAdapter())), 0, "no approval to the fee adapter");
    }

    /// An honest rebalance still works: with receiver = the destination market the intent
    /// is created and the funds are delivered to that market.
    function test_patched_rebalanceToMarketStillWorks() public {
        (MiniToken token, EverclearBridge bridge) = _deploy();
        token.mint(address(bridge), AMOUNT);

        bytes memory message = _buildMessage(address(token), _toBytes32(MARKET), AMOUNT);
        bridge.sendMsg(AMOUNT, MARKET, DST_CHAIN_ID, address(token), message, "");

        assertEq(token.balanceOf(MARKET), AMOUNT, "market received the rebalanced funds");
        assertEq(token.balanceOf(address(bridge)), 0, "bridge forwarded everything");
    }

    /// The excess-return branch still works: extracting more than the intent amount sends
    /// the difference straight back to the market, and the intent delivers the rest to it.
    function test_patched_excessReturnedToMarket() public {
        (MiniToken token, EverclearBridge bridge) = _deploy();
        token.mint(address(bridge), AMOUNT);

        bytes memory message = _buildMessage(address(token), _toBytes32(MARKET), 600 ether);
        bridge.sendMsg(AMOUNT, MARKET, DST_CHAIN_ID, address(token), message, "");

        assertEq(token.balanceOf(MARKET), AMOUNT, "400 returned + 600 via the intent");
        assertEq(token.balanceOf(address(bridge)), 0, "bridge forwarded everything");
    }

    function _deploy() internal returns (MiniToken token, EverclearBridge bridge) {
        token = new MiniToken("Input Asset", "IN");
        MockRoles roles = new MockRoles(address(this)); // this test contract is the rebalancer
        MockFeeAdapter feeAdapter = new MockFeeAdapter();
        bridge = new EverclearBridge(address(roles), address(feeAdapter));
    }

    function _toBytes32(address a) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(a)));
    }

    function _buildMessage(address inputAsset, bytes32 receiver, uint256 amount) internal pure returns (bytes memory) {
        uint32[] memory destinations = new uint32[](1);
        destinations[0] = DST_CHAIN_ID;

        IFeeAdapter.FeeParams memory feeParams = IFeeAdapter.FeeParams({fee: 0, deadline: 0, sig: ""});

        bytes memory body = abi.encode(
            destinations, receiver, inputAsset, bytes32(0), amount, uint24(0), uint48(0), bytes(""), feeParams
        );
        return abi.encodePacked(bytes4(0xdeadbeef), body);
    }
}
