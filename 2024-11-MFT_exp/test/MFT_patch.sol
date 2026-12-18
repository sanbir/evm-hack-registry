// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "./MFT_exp.sol";

// Patch verification for the MFT (Nov 2024) burn-on-sell pool drain.
//
// The fix (patch/fix.diff): the sell branch of MFT._tokenTransfer() no longer calls
// burnLiquidityPairTokens(tAmount), so a sell never burns MFT out of the PancakeSwap pair
// and never calls pair.sync(). The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/MFT.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-11-MFT_exp --match-path test/MFT_patch.sol -vv

contract MFTPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x29ee4526e3a4078ce37762dc864424a089ebba11.hex";
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IERC20 constant usdt = IERC20(BSC_USD);
    IERC20 constant mft = IERC20(MFT_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 44_097_964 - 1);
        vm.label(MFT_TOKEN, "MFT");
        vm.label(CAKE_LP, "MFT/USDT pair");
        vm.label(BSC_USD, "USDT");
    }

    function _applyPatch() internal {
        vm.etch(MFT_TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as test/MFT_exp.sol: deploy the exploit, the attacker EOA approves it.
    /// The fork state already has code at this test's first CREATE address (the original
    /// testExploit fails with CreateCollision), so the exploit is deployed with CREATE2.
    function _deployAttack() internal returns (AttackContract attack) {
        attack = new AttackContract{salt: bytes32(uint256(0x4d4654))}();
        vm.prank(MSF_EXPLOITER);
        mft.approve(address(attack), type(uint256).max);
    }

    /// Control: on the original code the attack drains the pair's USDT.
    function test_vulnerable_drainsPairUsdt() public {
        AttackContract attack = _deployAttack();
        uint256 pairUsdtBefore = usdt.balanceOf(CAKE_LP);
        uint256 usdtBefore = usdt.balanceOf(address(this));

        attack.transfer2(MFT_TOKEN, 14_000_000);

        uint256 profit = usdt.balanceOf(address(this)) - usdtBefore;
        emit log_named_decimal_uint("vulnerable: attacker profit (USDT)", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", usdt.balanceOf(CAKE_LP), 18);
        assertGt(profit, 33_000e18, "vulnerable MFT pair should be drained");
        assertLt(usdt.balanceOf(CAKE_LP), 1e18, "pair USDT side swept");
    }

    /// The patched token: the same attack reverts and the pair keeps all of its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        AttackContract attack = _deployAttack();
        uint256 pairUsdtBefore = usdt.balanceOf(CAKE_LP);
        uint256 pairMftBefore = mft.balanceOf(CAKE_LP);
        uint256 usdtBefore = usdt.balanceOf(address(this));

        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        attack.transfer2(MFT_TOKEN, 14_000_000);

        emit log_named_decimal_uint("patched: pair USDT", usdt.balanceOf(CAKE_LP), 18);
        emit log_named_decimal_uint("patched: pair MFT", mft.balanceOf(CAKE_LP), 18);
        assertEq(usdt.balanceOf(CAKE_LP), pairUsdtBefore, "pair keeps its USDT");
        assertEq(mft.balanceOf(CAKE_LP), pairMftBefore, "pair keeps its MFT");
        assertEq(usdt.balanceOf(address(this)), usdtBefore, "attacker gains nothing");
    }

    /// The patched token still sells normally: the seller pays the 1.5% fee, the pair receives the
    /// rest of the sold MFT (none of its own MFT is burned) and pays out the quoted USDT.
    function test_patched_sellStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000e18;
        vm.prank(MSF_EXPLOITER);
        mft.transfer(alice, amount);
        uint256 aliceMft = mft.balanceOf(alice);
        assertGt(aliceMft, 0, "alice holds MFT");

        uint256 deadBefore = mft.balanceOf(DEAD);
        uint256 aliceUsdtBefore = usdt.balanceOf(alice);

        address[] memory path = new address[](2);
        path[0] = MFT_TOKEN;
        path[1] = BSC_USD;
        vm.startPrank(alice);
        mft.approve(PANCAKE_ROUTER, aliceMft);
        uint256 pairMftBefore = mft.balanceOf(CAKE_LP);
        IPancakeRouter(payable(PANCAKE_ROUTER)).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            aliceMft, 0, path, alice, block.timestamp
        );
        vm.stopPrank();

        uint256 got = usdt.balanceOf(alice) - aliceUsdtBefore;
        emit log_named_decimal_uint("patched: alice sold MFT", aliceMft, 18);
        emit log_named_decimal_uint("patched: alice received USDT", got, 18);
        assertEq(mft.balanceOf(alice), 0, "alice sold everything");
        assertGt(got, 0, "alice is paid in USDT");
        assertEq(mft.balanceOf(DEAD), deadBefore, "no MFT burned out of the pair");
        // The pair holds at least its old MFT plus alice's tokens net of the 1.5% fee
        // (the fee swap the token runs first adds a little more).
        assertGe(mft.balanceOf(CAKE_LP), pairMftBefore + aliceMft - (aliceMft * 15) / 1000, "pair MFT grows");
        (uint112 r0,,) = IPancakePair(CAKE_LP).getReserves();
        assertEq(uint256(r0), mft.balanceOf(CAKE_LP), "reserve0 matches the pair's MFT balance");
    }
}
