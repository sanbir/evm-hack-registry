// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {Exploiter} from "./ReflexerGEB_exp.sol";

// Patch verification for the Reflexer GEB GebProxyActions incident (Sep 2026).
//
// The fix (patch/fix.diff): every GebProxyActions helper that forwards an owner-gated
// GebSafeManager / SAFEEngine call with the authority of address(this) (quitSystem,
// transferCollateral, transferSAFEOwnership, openSAFE, ...) carries an onlyDelegateCall
// guard: require(address(this) != GebProxyActions). Through a user's DSProxy address(this)
// is the proxy and nothing changes; called directly on the shared library it reverts, so
// the library can no longer act as the owner of the SAFEs registered to it.
//
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's
// exact compiler settings by crypto-training's scripts/build-poc-patch.mjs; it is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-ReflexerGEB_exp --match-path test/ReflexerGEB_patch.sol -vv

interface ISAFEEngineView {
    function safes(bytes32 collateralType, address safe) external view returns (uint256 lockedCollateral, uint256 generatedDebt);
    function tokenCollateral(bytes32 collateralType, address account) external view returns (uint256);
}

interface IManagerView {
    function safes(uint256 safe) external view returns (address handler);
    function ownsSAFE(uint256 safe) external view returns (address owner);
}

interface IGlobalSettlementLite {
    function processSAFE(bytes32 collateralType, address safe) external;
}

interface IGebProxyActionsFull {
    function quitSystem(address manager, uint256 safe, address dst) external;
    function transferSAFEOwnership(address manager, uint256 safe, address usr) external;
    function transferCollateral(address manager, uint256 safe, address dst, uint256 wad) external;
    function approveSAFEModification(address obj, address usr) external;
}

/// Minimal DSProxy stand-in: the owner's calls are DELEGATECALLed into the actions library,
/// exactly how GebProxyActions is meant to be used.
contract UserProxy {
    address public owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function execute(address target, bytes memory data) external returns (bytes memory response) {
        require(msg.sender == owner, "not-owner");
        bool ok;
        (ok, response) = target.delegatecall(data);
        if (!ok) {
            assembly {
                revert(add(response, 32), mload(response))
            }
        }
    }
}

contract ReflexerGEBPatchTest is Test {
    address constant ATTACKER = 0xB929C7215c0ec8EbAD5fBf73b1Da63bccfFf1896;
    address constant PROXY_ACTIONS = 0x84FE452d9fb495A335C74a225e6AD52C35eB8616;
    address constant MANAGER = 0xdF88b73462abD08f145b4b31edf4966C7129B255;
    address constant SAFE_ENGINE = 0xf0b7808b940b78bE81ad6F9E075Ce8be4A837E2c;
    address constant GLOBAL_SETTLEMENT = 0x4d37Ef04724fec8b80AAB3F6B7e7F4ef4181D9a9;
    bytes32 constant ETH_A = 0x4554482d41000000000000000000000000000000000000000000000000000000;
    uint256 constant FORK_BLOCK = 25_883_378;
    uint256 constant OWNS_SAFE_SLOT = 4; // GebSafeManager.ownsSAFE
    string constant PATCHED_RUNTIME = "patch/runtime/0x84fe452d9fb495a335c74a225e6ad52c35eb8616.hex";

    uint256[4] internal safeIds = [uint256(3), 5, 8, 18];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(PROXY_ACTIONS, "GebProxyActions");
        vm.label(MANAGER, "GebSafeManager");
        vm.label(SAFE_ENGINE, "SAFEEngine");
    }

    function _applyPatch() internal {
        vm.etch(PROXY_ACTIONS, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _lockedCollateralOfSafes() internal view returns (uint256 total) {
        for (uint256 i = 0; i < safeIds.length; i++) {
            (uint256 locked,) = ISAFEEngineView(SAFE_ENGINE).safes(ETH_A, IManagerView(MANAGER).safes(safeIds[i]));
            total += locked;
        }
    }

    /// Control: on the original library the attack migrates the four library-owned SAFEs and cashes out.
    function test_vulnerable_exploitDrainsLibraryOwnedSafes() public {
        uint256 lockedBefore = _lockedCollateralOfSafes();
        Exploiter exploiter = new Exploiter();
        uint256 ethBefore = address(exploiter).balance; // the CREATE address may hold dust in the fork state
        vm.prank(ATTACKER, ATTACKER);
        exploiter.run();
        uint256 profit = address(exploiter).balance - ethBefore;
        emit log_named_decimal_uint("vulnerable: SAFEs 3/5/8/18 locked ETH-A before", lockedBefore, 18);
        emit log_named_decimal_uint("vulnerable: SAFEs 3/5/8/18 locked ETH-A after", _lockedCollateralOfSafes(), 18);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", profit, 18);
        assertEq(_lockedCollateralOfSafes(), 0, "library-owned SAFEs emptied");
        assertApproxEqAbs(profit, 5_943_599_831_844_387_377, 1e15, "5.94 ETH stolen");
    }

    /// The same attack against the patched library reverts and every SAFE keeps its position.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 lockedBefore = _lockedCollateralOfSafes();
        uint256[4] memory debtBefore;
        for (uint256 i = 0; i < safeIds.length; i++) {
            assertEq(IManagerView(MANAGER).ownsSAFE(safeIds[i]), PROXY_ACTIONS, "still library-owned");
            (, debtBefore[i]) = ISAFEEngineView(SAFE_ENGINE).safes(ETH_A, IManagerView(MANAGER).safes(safeIds[i]));
        }

        Exploiter exploiter = new Exploiter();
        uint256 ethBefore = address(exploiter).balance; // the CREATE address may hold dust in the fork state
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("GebProxyActions/delegatecall-only"));
        exploiter.run();

        emit log_named_decimal_uint("patched: SAFEs 3/5/8/18 locked ETH-A before", lockedBefore, 18);
        emit log_named_decimal_uint("patched: SAFEs 3/5/8/18 locked ETH-A after", _lockedCollateralOfSafes(), 18);
        emit log_named_decimal_uint("patched: attacker ETH gained", address(exploiter).balance - ethBefore, 18);
        assertGt(lockedBefore, 0, "SAFEs hold collateral");
        assertEq(_lockedCollateralOfSafes(), lockedBefore, "collateral stays in the SAFEs");
        for (uint256 i = 0; i < safeIds.length; i++) {
            (, uint256 debt) = ISAFEEngineView(SAFE_ENGINE).safes(ETH_A, IManagerView(MANAGER).safes(safeIds[i]));
            assertEq(debt, debtBefore[i], "SAFE debt unchanged");
        }
        assertEq(address(exploiter).balance, ethBefore, "no ETH stolen");
        assertEq(ISAFEEngineView(SAFE_ENGINE).tokenCollateral(ETH_A, address(exploiter)), 0, "no collateral credited");
    }

    /// The other owner-gated helpers are closed to direct calls too (same root cause, other drain routes).
    function test_patched_directHelperCallsRevert() public {
        _applyPatch();
        address thief = makeAddr("thief");
        vm.startPrank(thief);
        vm.expectRevert(bytes("GebProxyActions/delegatecall-only"));
        IGebProxyActionsFull(PROXY_ACTIONS).transferSAFEOwnership(MANAGER, 5, thief);
        vm.expectRevert(bytes("GebProxyActions/delegatecall-only"));
        IGebProxyActionsFull(PROXY_ACTIONS).transferCollateral(MANAGER, 8, thief, 1);
        vm.stopPrank();
        assertEq(IManagerView(MANAGER).ownsSAFE(5), PROXY_ACTIONS, "ownership not transferred");
    }

    /// Honest use still works: the owner of a SAFE held by its own DSProxy quits the system
    /// through the patched library (DELEGATECALL), as Global Settlement users are meant to.
    function test_patched_proxyOwnerCanStillQuitSystem() public {
        _applyPatch();
        address user = makeAddr("user");
        UserProxy proxy = new UserProxy(user);
        uint256 safeId = 3;
        address handler = IManagerView(MANAGER).safes(safeId);

        // Model a correctly registered SAFE: its owner is the user's proxy, not the library.
        vm.store(MANAGER, keccak256(abi.encode(safeId, OWNS_SAFE_SLOT)), bytes32(uint256(uint160(address(proxy)))));
        assertEq(IManagerView(MANAGER).ownsSAFE(safeId), address(proxy));

        IGlobalSettlementLite(GLOBAL_SETTLEMENT).processSAFE(ETH_A, handler);
        (uint256 freeCollateral, uint256 debt) = ISAFEEngineView(SAFE_ENGINE).safes(ETH_A, handler);
        assertEq(debt, 0, "debt cleared by processSAFE");
        assertGt(freeCollateral, 0, "collateral left to quit");

        vm.startPrank(user);
        proxy.execute(
            PROXY_ACTIONS,
            abi.encodeCall(IGebProxyActionsFull.approveSAFEModification, (SAFE_ENGINE, MANAGER))
        );
        proxy.execute(
            PROXY_ACTIONS,
            abi.encodeCall(IGebProxyActionsFull.quitSystem, (MANAGER, safeId, address(proxy)))
        );
        vm.stopPrank();

        (uint256 handlerLocked,) = ISAFEEngineView(SAFE_ENGINE).safes(ETH_A, handler);
        (uint256 proxyLocked,) = ISAFEEngineView(SAFE_ENGINE).safes(ETH_A, address(proxy));
        emit log_named_decimal_uint("patched: ETH-A quit to the user's proxy", proxyLocked, 18);
        assertEq(handlerLocked, 0, "SAFE emptied");
        assertEq(proxyLocked, freeCollateral, "collateral moved to the owner's proxy");
    }
}
