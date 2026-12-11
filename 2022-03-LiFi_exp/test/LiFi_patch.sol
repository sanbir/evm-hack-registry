// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";
import "./LiFi_exp.sol";

// Patch verification for the LiFi (March 2022) arbitrary-call drain.
//
// The fix (patch/fix.diff): CBridgeFacet runs the caller's SwapData legs through
// _executeSwaps(), which requires both approveTo and callTo to be on the diamond's
// DEX whitelist (LibStorage.dexWhitelist at slot 0) before LibSwap.swap() executes
// the leg. This is the check LI.FI shipped after the exploit (Swapper.sol).
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain facet's exact compiler settings; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// The attack is ContractTest.testExploit() from test/LiFi_exp.sol, reused as is.
//
// Run: _shared/run_poc.sh 2022-03-LiFi_exp --match-path test/LiFi_patch.sol -vv

contract LiFiPatchTest is ContractTest {
    address constant FACET = 0x73a499e043B03FC047189Ab1bA72EB595FF1fC8E; // CBridgeFacet (delegatecall target)
    address constant ZEROX = 0xDef1C0ded9bec7F1a1670819833240f027b25EfF; // 0x Exchange Proxy (leg 0's DEX)
    address constant CBRIDGE = 0x5427FEFA711Eff984124bFBB1AB6fbf5E3DA1820;
    address constant T_USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address constant T_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant T_DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    // Two of the 36 approvers the attack drains (legs 4 and 36 of the PoC).
    address constant USDT_VICTIM = 0x8de133a0859B847623c282b4dc5E18dE5dBFD7d1; // 181,399.799730 USDT
    address constant DAI_VICTIM = 0x6E5c200A784ba062ab770E6d317637F2fC82E53d; // 5,359.46 DAI

    string constant PATCHED_RUNTIME = "patch/runtime/0x73a499e043b03fc047189ab1ba72eb595ff1fc8e.hex";
    string constant NOT_ALLOWED = "Contract call not allowed!";

    function _applyPatch() internal {
        vm.etch(FACET, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// What DexManagerFacet.addDex() does: dexWhitelist is the first member of the
    /// LibStorage struct at slot 0 of the diamond, so dexWhitelist[dex] is at
    /// keccak256(abi.encode(dex, 0)).
    function _whitelistDex(address dex) internal {
        vm.store(lifi, keccak256(abi.encode(dex, uint256(0))), bytes32(uint256(1)));
    }

    function _bal(address token, address who) internal view returns (uint256) {
        return IERC20(token).balanceOf(who);
    }

    /// Control: on the original facet the attack drains the approvers.
    function test_vulnerable_drainsApprovers() public {
        uint256 victimUsdt = _bal(T_USDT, USDT_VICTIM);
        uint256 victimDai = _bal(T_DAI, DAI_VICTIM);
        testExploit();
        vm.stopPrank();
        emit log_named_decimal_uint("vulnerable: receiver USDT", _bal(T_USDT, exploiter), 6);
        emit log_named_decimal_uint("vulnerable: receiver USDC", _bal(T_USDC, exploiter), 6);
        emit log_named_decimal_uint("vulnerable: receiver DAI", _bal(T_DAI, exploiter), 18);
        assertEq(_bal(T_USDT, exploiter), 368_745_289_642, "7 USDT drain legs land at the receiver");
        assertEq(_bal(T_USDT, USDT_VICTIM), victimUsdt - 181_399_799_730, "USDT approver drained");
        assertEq(_bal(T_DAI, DAI_VICTIM), victimDai - 5_359_458_621_755_364_862_525, "DAI approver drained");
    }

    /// The same attack, same fork state, against the patched facet: the swap loop
    /// reverts before any leg executes and no approver loses anything. (The fork has no
    /// DEX whitelisted yet, so leg 0 already fails the check.)
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimUsdt = _bal(T_USDT, USDT_VICTIM);
        uint256 victimDai = _bal(T_DAI, DAI_VICTIM);
        vm.expectRevert(bytes(NOT_ALLOWED));
        testExploit();
        vm.stopPrank();
        emit log_named_decimal_uint("patched: receiver USDT", _bal(T_USDT, exploiter), 6);
        assertEq(_bal(T_USDT, exploiter), 0, "receiver gets no USDT");
        assertEq(_bal(T_USDC, exploiter), 0, "receiver gets no USDC");
        assertEq(_bal(T_DAI, exploiter), 0, "receiver gets no DAI");
        assertEq(_bal(T_USDT, USDT_VICTIM), victimUsdt, "USDT approver keeps its tokens");
        assertEq(_bal(T_DAI, DAI_VICTIM), victimDai, "DAI approver keeps its tokens");
    }

    /// With the real DEX whitelisted (as LI.FI configured it), leg 0 passes the check and
    /// the first drain leg (callTo = a token, approveTo = address(0)) is what reverts.
    function test_patched_drainLegBlockedWithDexWhitelisted() public {
        _applyPatch();
        _whitelistDex(ZEROX);
        uint256 victimUsdt = _bal(T_USDT, USDT_VICTIM);
        vm.expectRevert(bytes(NOT_ALLOWED));
        testExploit();
        vm.stopPrank();
        assertEq(_bal(T_USDT, exploiter), 0, "receiver gets no USDT");
        assertEq(_bal(T_USDT, USDT_VICTIM), victimUsdt, "USDT approver keeps its tokens");
    }

    /// The patched facet still serves honest users: a USDT -> USDC swap on a whitelisted
    /// DEX followed by the cBridge send.
    function test_patched_swapAndBridgeViaWhitelistedDex() public {
        _applyPatch();
        _whitelistDex(ZEROX);
        address alice = makeAddr("alice");
        uint256 amount = 200e6; // 200 USDT, more than the diamond's own 105.29 USDT, so it is pulled from alice
        deal(T_USDT, alice, amount);

        ILIFI.LiFiData memory lifiData = ILIFI.LiFiData({
            transactionId: bytes32(uint256(1)),
            integrator: "li.finance",
            referrer: address(0),
            sendingAssetId: T_USDT,
            receivingAssetId: T_USDC,
            receiver: alice,
            destinationChainId: 42_161,
            amount: amount
        });
        address[] memory path = new address[](2);
        path[0] = T_USDT;
        path[1] = T_USDC;
        ILIFI.SwapData[] memory swaps = new ILIFI.SwapData[](1);
        swaps[0] = ILIFI.SwapData({
            callTo: ZEROX,
            approveTo: ZEROX,
            sendingAssetId: T_USDT,
            receivingAssetId: T_USDC,
            fromAmount: amount,
            // sellToUniswap(address[] tokens, uint256 sellAmount, uint256 minBuyAmount, bool isSushi)
            callData: abi.encodeWithSelector(bytes4(0xd9627aa4), path, amount, 190e6, false)
        });
        ILIFI.CBridgeData memory cData = ILIFI.CBridgeData({
            receiver: alice,
            token: T_USDC,
            amount: 0, // overwritten with the swap output
            dstChainId: 42_161,
            nonce: 1,
            maxSlippage: 255_921
        });

        uint256 diamondUsdc = _bal(T_USDC, lifi);
        uint256 bridgeUsdc = _bal(T_USDC, CBRIDGE);
        vm.startPrank(alice);
        IUSDT(T_USDT).approve(lifi, amount);
        ILIFI(lifi).swapAndStartBridgeTokensViaCBridge(lifiData, swaps, cData);
        vm.stopPrank();

        uint256 bridged = _bal(T_USDC, CBRIDGE) - bridgeUsdc;
        emit log_named_decimal_uint("patched: USDC bridged for alice", bridged, 6);
        assertEq(_bal(T_USDT, alice), 0, "alice's 200 USDT was swapped");
        assertGe(bridged, 190e6, "swap output (>= minBuyAmount) went into cBridge");
        assertEq(_bal(T_USDC, lifi), diamondUsdc, "the diamond keeps nothing");
    }
}
