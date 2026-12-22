// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {
    Exploit,
    WETH,
    CurveV2Pool,
    CurveConvex2Token,
    StuckMarker
} from "../patch/src/test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-.sol";

// Patched CurveConvex2Token: _exitPool passes use_eth = (TOKEN_1 is native ETH), which is
// false for this WETH vault, so the pool returns WETH and the exit no longer reverts.
// The control (attack succeeds on the original code) is the PoC's own test in
// test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-_exp.sol.
contract Patch_62490_NotionalHardcodedUseEth is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant DEPOSIT = 10 ether;

    // Same Exploit.run() as the PoC, against the patched vault: the withdrawal succeeds,
    // nothing is marked stuck, and the 10 WETH come back out of the pool.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        vm.deal(address(exp), DEPOSIT);
        exp.run();

        CurveConvex2Token vault = exp.vault();
        CurveV2Pool pool = exp.pool();
        StuckMarker stuck = exp.stuck();
        WETH weth = exp.weth();

        emit log_named_decimal_uint("WETH marked stuck              ", stuck.balanceOf(SINK), 18);
        emit log_named_decimal_uint("WETH back in the vault          ", weth.balanceOf(address(vault)), 18);
        emit log_named_decimal_uint("vault LP left in the pool       ", pool.lp(address(vault)), 18);

        assertEq(stuck.balanceOf(SINK), 0, "no funds may be stuck");
        assertEq(weth.balanceOf(address(vault)), DEPOSIT, "the exit must return the full 10 WETH");
        assertEq(pool.lp(address(vault)), 0, "the position must be fully exited");
        assertEq(weth.balanceOf(address(pool)), 0, "the pool keeps no vault WETH");
        assertEq(address(vault).balance, 0, "no native ETH was sent to the vault");
    }

    // Honest flow: deposit WETH, then exit in two parts; each exit returns WETH 1:1.
    function test_patched_depositAndWithdrawReturnWeth() public {
        vm.deal(address(this), DEPOSIT);

        WETH weth = new WETH();
        CurveV2Pool pool = new CurveV2Pool(weth);
        CurveConvex2Token vault = new CurveConvex2Token(address(pool), weth);

        weth.deposit{value: DEPOSIT}();
        weth.approve(address(vault), DEPOSIT);
        vault.deposit(DEPOSIT);

        assertEq(pool.lp(address(vault)), DEPOSIT, "entry mints LP for the WETH");
        assertEq(weth.balanceOf(address(pool)), DEPOSIT, "entry pulls WETH into the pool");

        uint256 out1 = vault.withdraw(4 ether);
        uint256 out2 = vault.withdraw(6 ether);

        emit log_named_decimal_uint("WETH returned by the patched exits", out1 + out2, 18);

        assertEq(out1, 4 ether, "first exit returns 4 WETH");
        assertEq(out2, 6 ether, "second exit returns 6 WETH");
        assertEq(weth.balanceOf(address(vault)), DEPOSIT, "vault holds the returned WETH");
        assertEq(pool.lp(address(vault)), 0, "position fully exited");
    }
}
