// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "./VictimsData.sol";
import {TRVExploit} from "./TheRedVillage_exp.sol";

// Patch verification for The Red Village (Polygon, Sep 2026) confused-deputy upgrade.
//
// The fix (patch/fix.diff): PolygonTRVRouter.forwardRequest() refuses calldata whose selector is
// one of the role-gated admin entry points every TRV service inherits (upgradeTo, upgradeToAndCall,
// setCoreRegistry). patch/runtime/<address>.hex is the patched router implementation compiled with
// the on-chain compiler settings (immutables carried over) by crypto-training's
// scripts/build-poc-patch.mjs: the same code the EVM Playground runs in "Patched" mode. It is
// etched over the router's implementation 0xad0c7d70...; the router proxy delegatecalls it.
//
// Run: _shared/run_poc.sh 2026-09-TheRedVillage_exp -vv
//      (the PoC forks Polygon online at the same URL and block as test/TheRedVillage_exp.sol)

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
}

interface IERC721Like {
    function ownerOf(uint256) external view returns (address);
}

interface IRouter {
    function forwardRequest(string calldata zone, string calldata service, bytes calldata data) external;
}

contract TheRedVillagePatchTest is Test {
    address constant ROUTER = 0xc97dCb0492412bFBBf47332F1B1b49e177e8f15C; // proxy
    address constant ROUTER_IMPL = 0xAd0c7D70c99a07f99ef24dFBB645Dc5E251b0B60; // verified implementation (patched)
    address constant SEASON_SERVICE = 0xb172E15974FEAAe221EbC0860B578Dd7B6B06b77;
    address constant ZOOKEEPER = 0x426d27190A2DdB87f1C6235F710e159a0A3774D4;
    address constant WETH = 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619;
    address constant ATTACKER = 0xa566592CB94475BaF5B46Ce373A260dfC9d0dF3F;
    bytes32 constant IMPL_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    string constant PATCHED_RUNTIME = "patch/runtime/0xad0c7d70c99a07f99ef24dfbb645dc5e251b0b60.hex";

    // A real user request: tx 0x78f694e9...add4 (block 51,930,157), sent by 0xAf44...8767, forwarded
    // SeasonService.burnChampions(ticket, [userSig, systemSig]) for SummonChampions #32975 and #32974.
    address constant USER_SENDER = 0xAf441BfB4897055A5338515813aB7D4d0CE18767;
    address constant CHAMPIONS = 0x57f698d99d964AeF66d974739b98Ec694724b1B8;
    address constant BURNER = 0xd92eD40B0e778f375E7C69138AF650561b2D6eC2;
    address constant BURN_TARGET = 0xCf17f199Dd1a9A701e3cc90ca145C6485a224b06;
    bytes constant BURN_REQUEST =
        hex"9c068c0b000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000001c0000000000000000000000000d92ed40b0e778f375e7c69138af650561b2d6ec2000000000000000000000000cf17f199dd1a9a701e3cc90ca145c6485a224b0600000000000000000000000000000000000000000000000000000000000000800000000000000000000000000000000000000000000000000000000000000120000000000000000000000000000000000000000000000000000000000000000200000000000000000000000057f698d99d964aef66d974739b98ec694724b1b800000000000000000000000000000000000000000000000000000000000080cf00000000000000000000000057f698d99d964aef66d974739b98ec694724b1b800000000000000000000000000000000000000000000000000000000000080ce0000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000000c000000000000000000000000000000000000000000000000000000000000000413bd353325902b58343fd44cb91b737e8a90de6a7a27730e2bf373b5d54496fae13faf744e3ae67e8268670a8d94c6f561186d004e34ed9844616773bb9ae052e1c0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000416c7587f2c1f19c33eb447190eee2c5953739962e1e925aa480b156bd5e0a1dcc4eaf0fd09e59654f35acc5ec4b37c96321707616fc39ce64d6bef349e10dafb51c00000000000000000000000000000000000000000000000000000000000000";

    function setUp() public {
        vm.createSelectFork("https://polygon.drpc.org", 94_200_340);
        vm.label(ROUTER, "PolygonTRVRouter");
        vm.label(SEASON_SERVICE, "SeasonService");
        vm.label(ZOOKEEPER, "TRVZooKeeper");
    }

    function _applyPatch() internal {
        vm.etch(ROUTER_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _impl() internal view returns (address) {
        return address(uint160(uint256(vm.load(SEASON_SERVICE, IMPL_SLOT))));
    }

    function _victimsWeth(address[] memory victims) internal view returns (uint256 total) {
        for (uint256 i = 0; i < victims.length; i++) total += IERC20Like(WETH).balanceOf(victims[i]);
    }

    /// Control: on the original router the PoC's attack upgrades SeasonService and sweeps the WETH.
    function test_vulnerable_exploitDrainsPlayers() public {
        (address[] memory victims, uint256[] memory amounts) = VictimsData.load();
        address implBefore = _impl();
        uint256 victimsBefore = _victimsWeth(victims);

        vm.startPrank(ATTACKER, ATTACKER);
        TRVExploit e = new TRVExploit();
        e.attack(victims, amounts);
        vm.stopPrank();

        uint256 profit = IERC20Like(WETH).balanceOf(ATTACKER);
        emit log_named_address("vulnerable: SeasonService impl before", implBefore);
        emit log_named_address("vulnerable: SeasonService impl after", _impl());
        emit log_named_decimal_uint("vulnerable: players lost WETH", victimsBefore - _victimsWeth(victims), 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH", profit, 18);
        assertTrue(_impl() != implBefore, "SeasonService was upgraded");
        assertEq(profit, 31_426_018_474_517_367_982, "attacker sweeps 31.426 WETH");
    }

    /// The patched router refuses to relay upgradeTo: same attack, nothing changes.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (address[] memory victims, uint256[] memory amounts) = VictimsData.load();
        address implBefore = _impl();
        uint256 victimsBefore = _victimsWeth(victims);
        uint256 zkBefore = IERC20Like(WETH).balanceOf(ZOOKEEPER);
        uint256 atkBefore = IERC20Like(WETH).balanceOf(ATTACKER);

        vm.startPrank(ATTACKER, ATTACKER);
        TRVExploit e = new TRVExploit();
        vm.expectRevert(bytes("Admin call not forwardable"));
        e.attack(victims, amounts);
        vm.stopPrank();

        emit log_named_address("patched: SeasonService impl after", _impl());
        emit log_named_decimal_uint("patched: players WETH (unchanged)", _victimsWeth(victims), 18);
        emit log_named_decimal_uint("patched: ZooKeeper WETH (unchanged)", IERC20Like(WETH).balanceOf(ZOOKEEPER), 18);
        emit log_named_decimal_uint("patched: attacker WETH", IERC20Like(WETH).balanceOf(ATTACKER), 18);
        assertEq(_impl(), implBefore, "SeasonService keeps its implementation");
        assertEq(_victimsWeth(victims), victimsBefore, "players keep their WETH");
        assertEq(IERC20Like(WETH).balanceOf(ZOOKEEPER), zkBefore, "ZooKeeper keeps its WETH");
        assertEq(IERC20Like(WETH).balanceOf(ATTACKER), atkBefore, "attacker gains nothing");
    }

    /// All three inherited admin entry points are refused, whoever sends them.
    function test_patched_adminSelectorsNotForwardable() public {
        _applyPatch();
        bytes[3] memory calls = [
            abi.encodeWithSignature("upgradeTo(address)", address(0xdead)),
            abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(0xdead), bytes("")),
            abi.encodeWithSignature("setCoreRegistry(address)", address(0xdead))
        ];
        for (uint256 i = 0; i < calls.length; i++) {
            vm.prank(ATTACKER);
            vm.expectRevert(bytes("Admin call not forwardable"));
            IRouter(ROUTER).forwardRequest("Season", "SeasonService", calls[i]);
        }
        assertEq(_impl(), 0x23f1dcB561A0D17E9A48fD379400759777B8fCAa, "implementation untouched");
    }

    /// The router still relays ordinary signed user requests: a real burnChampions request goes through.
    function test_patched_forwardsUserRequests() public {
        _applyPatch();
        assertEq(IERC721Like(CHAMPIONS).ownerOf(32975), BURNER);
        assertEq(IERC721Like(CHAMPIONS).ownerOf(32974), BURNER);

        vm.prank(USER_SENDER);
        IRouter(ROUTER).forwardRequest("Season", "SeasonService", BURN_REQUEST);

        assertEq(IERC721Like(CHAMPIONS).ownerOf(32975), BURN_TARGET, "champion #32975 burnt");
        assertEq(IERC721Like(CHAMPIONS).ownerOf(32974), BURN_TARGET, "champion #32974 burnt");
        emit log_string("patched: forwarded burnChampions moved #32975 and #32974 to the burn target");
    }
}
