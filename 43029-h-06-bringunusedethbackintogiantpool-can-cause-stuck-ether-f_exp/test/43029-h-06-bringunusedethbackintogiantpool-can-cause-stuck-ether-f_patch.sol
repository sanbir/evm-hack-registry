// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): bringUnusedETHBackIntoGiantPool
// credits the returned ETH with idleETH += _amount, the accounting Stakehouse shipped in
// lsd-contracts. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/43029-h-06-bringunusedethbackintogiantpool-can-cause-stuck-ether-f.sol";

// Patch verification for finding 43029 (H-06: bringUnusedETHBackIntoGiantPool leaves
// returned ETH unaccounted in idleETH). The control (the ETH stays stuck on the original
// code) is the PoC's own test, test/43029-h-06-bringunusedethbackintogiantpool-can-cause-stuck-ether-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantPoolStuckFundsPatchTest is Test {
    /// Same run, patched pool: idleETH is restored after bring-back, so the exploit's
    /// check that idleETH stayed at 0 reverts and the 1 ETH is not left frozen.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GiantMevAndFeesPool pool = e.pool();
        StakingFundsVault vault = e.vault();

        uint256 depositAmount = e.DEPOSIT_AMOUNT();
        vm.expectRevert(bytes("idleETH stayed stuck at 0 despite the pool holding the ETH again"));
        e.run{value: depositAmount}();

        // run() rolled back: the deposit, stake and bring-back never stuck, and the
        // 1 ETH sent with run() returned to this test.
        assertEq(address(pool).balance, 0, "pool holds nothing after the revert");
        assertEq(pool.idleETH(), 0, "idleETH unchanged");
        assertEq(address(vault).balance, 0, "vault empty");
        assertEq(pool.giantLPBalanceOf(address(e)), 0, "no giant LP minted");
        assertEq(pool.giantLPTotalSupply(), 0, "no giant LP supply");
    }

    /// Honest round-trip still works: after staking and bringing the unused ETH back,
    /// idleETH matches the pool balance and the depositor can withdraw the 1 ETH.
    function test_patched_bringBackRestoresIdleAndWithdraw() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        StakingFundsVault vault = new StakingFundsVault();

        address depositor = makeAddr("depositor");
        vm.deal(depositor, 1 ether);

        vm.prank(depositor);
        pool.depositETH{value: 1 ether}(1 ether);
        assertEq(pool.idleETH(), 1 ether, "deposit credited as idle");

        pool.depositETHForStakingViaVault(vault, 1 ether);
        assertEq(pool.idleETH(), 0, "staked ETH is no longer idle");
        assertEq(address(vault).balance, 1 ether, "vault holds the ETH");
        assertEq(address(pool).balance, 0, "pool paid the vault");

        pool.bringUnusedETHBackIntoGiantPool(vault, 1 ether);
        assertEq(address(pool).balance, 1 ether, "pool holds the ETH again");
        assertEq(pool.idleETH(), 1 ether, "returned ETH is idle again");
        assertEq(address(vault).balance, 0, "vault paid everything back");

        vm.prank(depositor);
        pool.withdrawETH(1 ether);

        assertEq(depositor.balance, 1 ether, "depositor got the ETH back");
        assertEq(pool.idleETH(), 0, "idleETH cleared on withdraw");
        assertEq(address(pool).balance, 0, "pool paid the depositor");
        assertEq(pool.giantLPBalanceOf(depositor), 0, "giant LP burned");
    }
}
