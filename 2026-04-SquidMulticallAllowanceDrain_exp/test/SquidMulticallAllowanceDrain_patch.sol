// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the SquidMulticall allowance drain (BSC, April 2026).
//
// The fix (patch/fix.diff): run() starts with require(msg.sender == SQUID_ROUTER), where
// SQUID_ROUTER is a constant holding the Squid router (0xce16...D666, whose squidMulticall()
// is this contract). Before each external call, run() also rejects a token transfer whose
// `from` is not the multicall: transferFrom (0x23b872dd, ERC20 and ERC721), ERC721
// safeTransferFrom (0x42842e0e, 0xb88d4fde) and ERC1155 safeTransferFrom / safeBatchTransferFrom
// (0xf242432a, 0x2eb2c2d6). The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain contract's exact compiler settings; it is built
// by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-04-SquidMulticallAllowanceDrain_exp --match-path test/SquidMulticallAllowanceDrain_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

interface ISquidMulticallP {
    enum CallType {
        Default,
        FullTokenBalance,
        FullNativeBalance,
        CollectTokenBalance
    }

    struct Call {
        CallType callType;
        address target;
        uint256 value;
        bytes callData;
        bytes payload;
    }

    function run(Call[] calldata calls) external payable;
}

/// The fork dump has no code at the router. This forwarder is only the public entry's
/// native-token branch: skip the pull and call run() with the supplied calls.
contract RouterForwarder {
    address constant SQUID_MULTICALL = 0xaD6Cea45f98444a922a2b4fE96b8C90F0862D2F4;

    function fundAndRunMulticall(address, uint256, ISquidMulticallP.Call[] calldata calls) external payable {
        ISquidMulticallP(SQUID_MULTICALL).run(calls);
    }
}

contract SquidMulticallPatchTest is Test {
    address constant ATTACKER = 0xe02b595CA69d8D3e120043536e6e76caea385A82;
    address constant VICTIM = 0xaCc0c1f672B03B9a5fED4535f840f09B85f40E98;
    address constant SQUID_MULTICALL = 0xaD6Cea45f98444a922a2b4fE96b8C90F0862D2F4;
    address constant SQUID_ROUTER = 0xce16F69375520ab01377ce7B88f5BA8C48F8D666;
    IToken constant ETH_TOKEN = IToken(0x2170Ed0880ac9A755fd29B2688956BD959F933F8);
    uint256 constant DRAIN_AMOUNT = 1 ether;

    string constant PATCHED_RUNTIME = "patch/runtime/0xad6cea45f98444a922a2b4fe96b8c90f0862d2f4.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 91_122_249);
        vm.label(ATTACKER, "Attacker");
        vm.label(VICTIM, "Victim");
        vm.label(SQUID_MULTICALL, "SquidMulticall");
        vm.label(SQUID_ROUTER, "SquidRouter");
        vm.label(address(ETH_TOKEN), "ETH Token");
    }

    function _applyPatch() internal {
        vm.etch(SQUID_MULTICALL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The exploit transaction's single Default call: transferFrom(victim, attacker, 1 ETH).
    function _attackCalls() internal pure returns (ISquidMulticallP.Call[] memory calls) {
        calls = new ISquidMulticallP.Call[](1);
        calls[0] = ISquidMulticallP.Call({
            callType: ISquidMulticallP.CallType.Default,
            target: address(ETH_TOKEN),
            value: 0,
            callData: abi.encodeCall(IToken.transferFrom, (VICTIM, ATTACKER, DRAIN_AMOUNT)),
            payload: bytes("")
        });
    }

    /// Control: on the original code the attacker drains 1 ETH through the victim's allowance.
    function test_vulnerable_drainsApprovedVictim() public {
        uint256 victimBefore = ETH_TOKEN.balanceOf(VICTIM);
        uint256 attackerBefore = ETH_TOKEN.balanceOf(ATTACKER);
        assertEq(ETH_TOKEN.allowance(VICTIM, SQUID_MULTICALL), type(uint256).max, "precondition: infinite allowance");

        vm.prank(ATTACKER, ATTACKER);
        ISquidMulticallP(SQUID_MULTICALL).run(_attackCalls());

        uint256 gain = ETH_TOKEN.balanceOf(ATTACKER) - attackerBefore;
        uint256 loss = victimBefore - ETH_TOKEN.balanceOf(VICTIM);
        emit log_named_decimal_uint("vulnerable: attacker gain (ETH)", gain, 18);
        emit log_named_decimal_uint("vulnerable: victim loss (ETH)", loss, 18);
        assertEq(gain, DRAIN_AMOUNT, "attacker should receive 1 ETH");
        assertEq(loss, DRAIN_AMOUNT, "victim should lose 1 ETH");
    }

    /// The patched contract: the same call from the attacker reverts; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = ETH_TOKEN.balanceOf(VICTIM);
        uint256 attackerBefore = ETH_TOKEN.balanceOf(ATTACKER);
        uint256 allowanceBefore = ETH_TOKEN.allowance(VICTIM, SQUID_MULTICALL);
        assertEq(allowanceBefore, type(uint256).max, "precondition: infinite allowance");
        ISquidMulticallP.Call[] memory calls = _attackCalls();

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("SquidMulticall: caller is not the router"));
        ISquidMulticallP(SQUID_MULTICALL).run(calls);

        emit log_named_decimal_uint("patched: victim balance (ETH)", ETH_TOKEN.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: attacker balance (ETH)", ETH_TOKEN.balanceOf(ATTACKER), 18);
        assertEq(ETH_TOKEN.balanceOf(VICTIM), victimBefore, "victim keeps its ETH");
        assertEq(ETH_TOKEN.balanceOf(ATTACKER), attackerBefore, "attacker gets nothing");
        assertEq(ETH_TOKEN.allowance(VICTIM, SQUID_MULTICALL), allowanceBefore, "allowance not spent");
    }

    /// The patch keeps the router flow working: the router funds the multicall and runs a route
    /// with a Default call and a FullTokenBalance call, which pay out the multicall's own tokens.
    function test_patched_routerRouteStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(ETH_TOKEN), SQUID_MULTICALL, 2 ether); // what the router transfers in before run()

        ISquidMulticallP.Call[] memory calls = new ISquidMulticallP.Call[](2);
        calls[0] = ISquidMulticallP.Call({
            callType: ISquidMulticallP.CallType.Default,
            target: address(ETH_TOKEN),
            value: 0,
            callData: abi.encodeCall(IToken.transfer, (alice, 0.5 ether)),
            payload: bytes("")
        });
        calls[1] = ISquidMulticallP.Call({
            callType: ISquidMulticallP.CallType.FullTokenBalance,
            target: address(ETH_TOKEN),
            value: 0,
            callData: abi.encodeCall(IToken.transfer, (bob, 0)), // amount (param 1) filled in by run()
            payload: abi.encode(address(ETH_TOKEN), uint256(1))
        });

        vm.prank(SQUID_ROUTER);
        ISquidMulticallP(SQUID_MULTICALL).run(calls);

        emit log_named_decimal_uint("patched: alice received (ETH)", ETH_TOKEN.balanceOf(alice), 18);
        emit log_named_decimal_uint("patched: bob received (ETH)", ETH_TOKEN.balanceOf(bob), 18);
        assertEq(ETH_TOKEN.balanceOf(alice), 0.5 ether, "Default call paid alice");
        assertEq(ETH_TOKEN.balanceOf(bob), 1.5 ether - 1, "FullTokenBalance paid bob the balance minus 1 wei");
        assertEq(ETH_TOKEN.balanceOf(SQUID_MULTICALL), 1, "1 wei hot balance stays");
    }

    /// fundAndRunMulticall forwards the supplied calls into run() with the router as msg.sender.
    /// The dump has no router code, so the test etches that one forward at the router address.
    function test_patched_routerForwardedTransferFromBlocked() public {
        _applyPatch();
        RouterForwarder deployed = new RouterForwarder();
        vm.etch(SQUID_ROUTER, address(deployed).code);

        uint256 victimBefore = ETH_TOKEN.balanceOf(VICTIM);
        uint256 allowanceBefore = ETH_TOKEN.allowance(VICTIM, SQUID_MULTICALL);
        assertEq(victimBefore, 1.507274710552108619 ether, "recorded approved balance");
        assertEq(allowanceBefore, type(uint256).max, "precondition: infinite allowance");

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("SquidMulticall: transferFrom source"));
        RouterForwarder(SQUID_ROUTER).fundAndRunMulticall(
            0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE, 0, _attackCalls()
        );

        assertEq(ETH_TOKEN.balanceOf(VICTIM), victimBefore, "approved balance unchanged");
        assertEq(ETH_TOKEN.allowance(VICTIM, SQUID_MULTICALL), type(uint256).max, "allowance not spent");
    }

    /// The same source check covers the NFT spend calls an approval to the multicall would allow.
    /// The check runs before the external call, so the target needs no code.
    function test_patched_routerForwardedNftTransfersBlocked() public {
        _applyPatch();
        RouterForwarder deployed = new RouterForwarder();
        vm.etch(SQUID_ROUTER, address(deployed).code);
        address nft = makeAddr("nft");

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        bytes[] memory spends = new bytes[](4);
        spends[0] = abi.encodeWithSelector(bytes4(0x42842e0e), VICTIM, ATTACKER, uint256(1));
        spends[1] = abi.encodeWithSelector(bytes4(0xb88d4fde), VICTIM, ATTACKER, uint256(1), bytes(""));
        spends[2] = abi.encodeWithSelector(bytes4(0xf242432a), VICTIM, ATTACKER, uint256(1), uint256(1), bytes(""));
        spends[3] = abi.encodeWithSelector(bytes4(0x2eb2c2d6), VICTIM, ATTACKER, ids, ids, bytes(""));

        for (uint256 i = 0; i < spends.length; i++) {
            ISquidMulticallP.Call[] memory calls = new ISquidMulticallP.Call[](1);
            calls[0] = ISquidMulticallP.Call({
                callType: ISquidMulticallP.CallType.Default,
                target: nft,
                value: 0,
                callData: spends[i],
                payload: bytes("")
            });
            vm.prank(ATTACKER, ATTACKER);
            vm.expectRevert(bytes("SquidMulticall: transferFrom source"));
            RouterForwarder(SQUID_ROUTER).fundAndRunMulticall(
                0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE, 0, calls
            );
        }
    }
}
