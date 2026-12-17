// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {BCT as BCTExploit} from "./2023-12-BCT.sol";

// Patch verification for the BCT (Dec 2023) referral-reward drain.
//
// The fix (patch/fix.diff): takeAllFee() passes the fee it just took
// (payToken + marketing = 15% of the trade) to promoteReward() instead of the
// full traded amount, so the five referral tiers (15/10/5/5/5%) pay out at most
// 40% of the fee, 6% of the trade, instead of 40% of the trade. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/Token.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// The attack is the Playground's standalone exploit (test/2023-12-BCT.sol), a
// verbatim copy of test/BCT_exp.sol's inline attack. It is deployed with CREATE2:
// the fork state already holds code at the test contract's first CREATE address
// (the original test/BCT_exp.sol fails offline with CreateCollision for that reason).
//
// Run offline: _shared/run_poc.sh 2023-12-BCT_exp --match-path test/BCT_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IBCTToken {
    function inviter(address) external view returns (address);
    function payTokenAddress() external view returns (address);
}

interface IRouter {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract BCTPatchTest is Test {
    address constant BCT_TOKEN = 0x70ca72BB4A1386439a2a51476f2335A31005EBe8;
    address constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955; // BCT's base token ("BUSD" in the PoC)
    address constant CAKE_LP = 0x5A25B8576B14699bbb15947111f5811E58B39A82; // BCT/USDT pair = BCT's uniswapV2Pair
    address constant PAY_TOKEN = 0x8eBeb2bf3C6CA7d5C6b345515e368E94Eda0aB26; // promotion-reward wallet
    IRouter constant ROUTER = IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);

    string constant PATCHED_RUNTIME = "patch/runtime/0x70ca72bb4a1386439a2a51476f2335a31005ebe8.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 34_204_710 - 1);
        vm.label(BCT_TOKEN, "BCT");
        vm.label(PAY_TOKEN, "payTokenAddress");
        vm.label(CAKE_LP, "BCT/USDT pair");
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(BCT_TOKEN, code);
    }

    function _deployExploit() internal returns (BCTExploit exploit) {
        exploit = new BCTExploit{salt: bytes32(uint256(0xbc7))}();
        vm.deal(address(exploit), 0.1 ether); // the test's deal(address(this), 0.1 ether)
    }

    function _bct(address a) internal view returns (uint256) {
        return IERC20Like(BCT_TOKEN).balanceOf(a);
    }

    /// Control: the unpatched token pays the self-referral chain and the attacker keeps ~10.15 WBNB.
    function test_vulnerable_promotionPoolDrained() public {
        BCTExploit exploit = _deployExploit();
        uint256 poolBefore = _bct(PAY_TOKEN);
        exploit.testExploit();
        uint256 profit = IERC20Like(WBNB).balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: promotion pool BCT before", poolBefore, 18);
        emit log_named_decimal_uint("vulnerable: promotion pool BCT after", _bct(PAY_TOKEN), 18);
        assertGt(profit, 10 ether, "vulnerable token should be farmed for > 10 WBNB");
    }

    /// The patched token: the same attack cannot repay its flash loan, so the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        BCTExploit exploit = _deployExploit();
        uint256 poolBefore = _bct(PAY_TOKEN);
        uint256 lpWbnbBefore = IERC20Like(WBNB).balanceOf(0x88b3EB62e363d9f153BeAb49c5C2EF2E785a375a);

        vm.expectRevert();
        exploit.testExploit();

        emit log_named_decimal_uint("patched: attacker WBNB", IERC20Like(WBNB).balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: promotion pool BCT", _bct(PAY_TOKEN), 18);
        assertEq(IERC20Like(WBNB).balanceOf(address(exploit)), 0, "attacker gains no WBNB");
        assertEq(_bct(PAY_TOKEN), poolBefore, "promotion pool keeps its BCT");
        assertEq(
            IERC20Like(WBNB).balanceOf(0x88b3EB62e363d9f153BeAb49c5C2EF2E785a375a),
            lpWbnbBefore,
            "BCT/WBNB pool keeps its WBNB"
        );
    }

    /// The patch keeps the referral program working: an honest buy through BCT's pair pays the
    /// buyer's inviter 15% of the fee that buy paid, out of the promotion wallet.
    function test_patched_referralRewardPaidFromFee() public {
        _applyPatch();
        address alice = makeAddr("alice"); // the inviter
        address bob = makeAddr("bob"); // the invited buyer
        deal(BCT_TOKEN, alice, 100 ether);
        deal(BCT_TOKEN, bob, 0.01 ether);

        // bindInviter: bob sends 1e15 to alice, alice answers with 5e14 -> inviter[bob] = alice.
        vm.prank(bob);
        IERC20Like(BCT_TOKEN).transfer(alice, 1e15);
        vm.prank(alice);
        IERC20Like(BCT_TOKEN).transfer(bob, 5e14);
        assertEq(IBCTToken(BCT_TOKEN).inviter(bob), alice, "referral bound");

        // bob buys BCT with 1 USDT through PancakeSwap.
        deal(USDT, bob, 1 ether);
        address[] memory path = new address[](2);
        path[0] = USDT;
        path[1] = BCT_TOKEN;
        uint256 lpBefore = _bct(CAKE_LP);
        uint256 aliceBefore = _bct(alice);
        uint256 bobBefore = _bct(bob);
        uint256 poolBefore = _bct(PAY_TOKEN);
        vm.startPrank(bob);
        IERC20Like(USDT).approve(address(ROUTER), 1 ether);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(1 ether, 0, path, bob, block.timestamp);
        vm.stopPrank();

        uint256 bought = lpBefore - _bct(CAKE_LP); // BCT that left the pair (before fees)
        uint256 payToken = bought * 1 / 100;
        uint256 marketing = bought * 14 / 100;
        uint256 reward = (payToken + marketing) * 15 / 100;
        emit log_named_decimal_uint("patched: BCT bought (gross)", bought, 18);
        emit log_named_decimal_uint("patched: alice's referral reward", _bct(alice) - aliceBefore, 18);

        assertGt(bought, 0, "buy executed");
        assertEq(_bct(bob) - bobBefore, bought - payToken - marketing, "buyer gets the trade minus the 15% fee");
        assertEq(_bct(alice) - aliceBefore, reward, "inviter gets 15% of the fee");
        assertEq(_bct(PAY_TOKEN), poolBefore + payToken - reward, "reward comes from the promotion wallet");
        assertLt(reward, payToken + marketing, "reward is below the fee the trade paid");
    }
}
