// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {PledgeAttacker} from "./2024-12-Pledge.sol";

// Patch verification for the Pledge (BSC, Dec 2024) drain.
//
// The fix (patch/fix.diff): the swap helpers swapTokenU and swapToken, which spend
// Pledge's own MFT / USDT and send the output to a caller-chosen _target, change from
// `public` to `internal`. pledgeU (and swapTokenForFund) still call them internally.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/Pledge.sol) compiled with the on-chain contract's exact compiler settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2024-12-Pledge_exp --match-path test/Pledge_patch.sol -vv

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IPledgeP {
    function swapTokenU(uint256 amount, address _target) external;
    function swapToken(uint256 amount, address _target) external;
    function pledgeU(address _operAddress, uint256 _usdtAmount) external returns (bool);
}

interface IMainPledgeP {
    function pledgeU(address _operAddress, uint256 _usdtAmount) external returns (uint256);
    function getInternalPriceEnable() external view returns (bool);
}

contract PledgePatchTest is Test {
    address constant PLEDGE = 0x061944c0f3c2d7DABafB50813Efb05c4e0c952e1;
    address constant MFT = 0x4E5A19335017D69C986065B21e9dfE7965f84413;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address constant PAIR = 0x8b98e36dFF7E5aD41b304FFF2aCf1D3D2368384A;
    string constant PATCHED_RUNTIME = "patch/runtime/0x061944c0f3c2d7dabafb50813efb05c4e0c952e1.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 44_555_337);
        vm.label(PLEDGE, "Pledge");
        vm.label(MFT, "MFT");
        vm.label(USDT, "USDT");
        vm.label(PAIR, "MFT/USDT pair");
    }

    function _applyPatch() internal {
        vm.etch(PLEDGE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the same attacker contract sells all of Pledge's MFT
    /// and receives the pair's USDT.
    function test_vulnerable_exploitDrainsPledgeMft() public {
        uint256 mftBefore = IERC20P(MFT).balanceOf(PLEDGE);
        PledgeAttacker attacker = new PledgeAttacker();
        attacker.testExploit();
        uint256 profit = IERC20P(USDT).balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: Pledge MFT before", mftBefore, 18);
        emit log_named_decimal_uint("vulnerable: Pledge MFT after", IERC20P(MFT).balanceOf(PLEDGE), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT", profit, 18);
        assertEq(IERC20P(MFT).balanceOf(PLEDGE), 0, "Pledge's MFT is sold");
        assertGt(profit, 14_994 ether, "attacker receives ~14,994 USDT");
    }

    /// The patched contract: the same attack reverts, Pledge keeps its MFT and the pair its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 mftBefore = IERC20P(MFT).balanceOf(PLEDGE);
        uint256 pairUsdtBefore = IERC20P(USDT).balanceOf(PAIR);
        PledgeAttacker attacker = new PledgeAttacker();

        vm.expectRevert(bytes(""));
        attacker.testExploit();

        emit log_named_decimal_uint("patched: Pledge MFT", IERC20P(MFT).balanceOf(PLEDGE), 18);
        emit log_named_decimal_uint("patched: pair USDT", IERC20P(USDT).balanceOf(PAIR), 18);
        emit log_named_decimal_uint("patched: attacker USDT", IERC20P(USDT).balanceOf(address(attacker)), 18);
        assertEq(IERC20P(MFT).balanceOf(PLEDGE), mftBefore, "Pledge keeps all its MFT");
        assertEq(IERC20P(USDT).balanceOf(PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(IERC20P(USDT).balanceOf(address(attacker)), 0, "attacker gets nothing");
    }

    /// Neither helper that takes a caller-chosen recipient is reachable from outside any more.
    function test_patched_swapHelpersNotCallableFromOutside() public {
        _applyPatch();
        address eve = makeAddr("eve");
        uint256 mftBefore = IERC20P(MFT).balanceOf(PLEDGE);

        vm.prank(eve);
        (bool ok,) = PLEDGE.call(abi.encodeCall(IPledgeP.swapTokenU, (1 ether, eve)));
        assertFalse(ok, "swapTokenU is not an entry point");

        vm.prank(eve);
        (ok,) = PLEDGE.call(abi.encodeCall(IPledgeP.swapToken, (0, eve)));
        assertFalse(ok, "swapToken is not an entry point");

        assertEq(IERC20P(MFT).balanceOf(PLEDGE), mftBefore);
        assertEq(IERC20P(USDT).balanceOf(eve), 0);
        assertEq(IERC20P(MFT).balanceOf(eve), 0);
    }

    /// The staking flow still works and still uses the (now internal) swapTokenU: a user's
    /// 200 USDT stake is split 5% / 70% / 25% and Pledge sells 0.0001 MFT for the 5% wallet.
    ///
    /// The fork dump only holds the storage the attack touched, so this test writes the
    /// slots pledgeU reads with their real values at the fork block (read from a BSC archive
    /// node with `cast storage`): slot 1 `cc` = MainPledge 0x882B…E49E, slots 6/7/8 = the
    /// 5u/25u/70u wallets, slot 12 `_decimals` = 1e18. MainPledge's code is not in the dump,
    /// so its two calls are mocked: pledgeU returns 0 frozen tokens, and
    /// getInternalPriceEnable returns false to take the branch that calls swapTokenU.
    function test_patched_pledgeUStillSwapsThroughInternalHelper() public {
        _applyPatch();
        address mainPledge = 0x882B7F0CE61dF512c9e2E34D53193f2022FbE49E;
        address w5 = 0x882B7F0CE61dF512c9e2E34D53193f2022FbE49E;
        address w25 = 0x044AE0Bfeb4914Ee2Bb2D1502B2Bfe481FA93E84;
        address w70 = 0x38a623c73452f97A3482f8A652A43C296bCEed0b;
        vm.store(PLEDGE, bytes32(uint256(1)), bytes32(uint256(uint160(mainPledge))));
        vm.store(PLEDGE, bytes32(uint256(6)), bytes32(uint256(uint160(w5))));
        vm.store(PLEDGE, bytes32(uint256(7)), bytes32(uint256(uint160(w25))));
        vm.store(PLEDGE, bytes32(uint256(8)), bytes32(uint256(uint160(w70))));
        vm.store(PLEDGE, bytes32(uint256(12)), bytes32(uint256(1e18)));
        vm.etch(mainPledge, hex"00");
        vm.mockCall(mainPledge, abi.encodeWithSelector(IMainPledgeP.pledgeU.selector), abi.encode(uint256(0)));
        vm.mockCall(mainPledge, abi.encodeWithSelector(IMainPledgeP.getInternalPriceEnable.selector), abi.encode(false));

        address alice = makeAddr("alice");
        uint256 stake = 200 ether;
        deal(USDT, alice, stake);
        vm.prank(alice);
        IERC20P(USDT).approve(PLEDGE, stake);

        uint256 mftBefore = IERC20P(MFT).balanceOf(PLEDGE);
        uint256 w5Before = IERC20P(USDT).balanceOf(w5);
        uint256 w25Before = IERC20P(USDT).balanceOf(w25);
        uint256 w70Before = IERC20P(USDT).balanceOf(w70);

        vm.prank(alice);
        assertTrue(IPledgeP(PLEDGE).pledgeU(alice, stake));

        uint256 swapOut = IERC20P(USDT).balanceOf(w5) - w5Before - stake / 20;
        emit log_named_decimal_uint("patched pledgeU: MFT sold by Pledge", mftBefore - IERC20P(MFT).balanceOf(PLEDGE), 18);
        emit log_named_decimal_uint("patched pledgeU: USDT from the internal swap", swapOut, 18);
        assertEq(IERC20P(USDT).balanceOf(alice), 0, "stake taken");
        assertEq(IERC20P(USDT).balanceOf(w25) - w25Before, stake / 4, "25% wallet paid");
        assertEq(IERC20P(USDT).balanceOf(w70) - w70Before, (stake * 7) / 10, "70% wallet paid");
        assertEq(mftBefore - IERC20P(MFT).balanceOf(PLEDGE), 100000000000000, "internal swapTokenU sold 0.0001 MFT");
        assertGt(swapOut, 0, "swap proceeds went to the 5% wallet");
    }
}
