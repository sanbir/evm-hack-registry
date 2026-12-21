// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidityPool records
// the deposit block and refuses a withdraw in that same block, as Hexens
// recommended for RUSH1-7. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake.sol";

// Patch verification for finding 56660 (Rush launch fee bypass via same-tx stake).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56660-rush1-7-rusherc20-launch-fee-bypass-due-to-flash-loan-stake_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56660PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant HONEST = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched pool: the same-block withdraw reverts, so the 90 pool
    /// fee stays in the vault and the attacker keeps none of it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("same block"));
        e.run();

        // run() rolled back: the attacker never received the 89.1 fee share.
        assertEq(address(e.weth()), address(0), "run rolled back");
        assertEq(ATTACKER.balance, 0, "attacker eoa untouched");

        // Replay the same steps against a live patched pool so the harm assertion
        // is on the vault, not only on the revert.
        WETH weth = new WETH();
        LiquidityPool pool = new LiquidityPool(weth, true);
        Pair pair = new Pair();
        LiquidityDeployer deployer = new LiquidityDeployer(weth, pool, pair, address(this));
        pool.seed(HONEST, 1 ether);
        weth.mint(address(this), 99 ether);
        weth.approve(address(pool), 99 ether);
        pool.deposit(99 ether);
        uint256 poolFee = deployer.deployLiquidity(1 ether, 1, 100 ether);
        assertEq(poolFee, 90 ether, "pool fee is 90");
        assertEq(weth.balanceOf(address(pool)), 190 ether, "deposits plus the 90 fee");

        vm.expectRevert(bytes("same block"));
        pool.withdraw(99 ether);

        assertEq(weth.balanceOf(address(pool)), 190 ether, "pool keeps deposits and the fee");
        assertEq(weth.balanceOf(address(this)), 0, "staker withdrew nothing");
        assertEq(weth.balanceOf(ATTACKER), 0, "attacker kept none of the fee");
        assertEq(pool.sharesOf(address(this)), 99 ether, "shares still held");
    }

    /// An honest staker can still deposit, wait a block, and withdraw the stake.
    /// A later launch still pays 10 to the pair and 90 into the pool.
    function test_patched_depositThenNextBlockWithdrawWorks() public {
        WETH weth = new WETH();
        LiquidityPool pool = new LiquidityPool(weth, true);
        Pair pair = new Pair();
        LiquidityDeployer deployer = new LiquidityDeployer(weth, pool, pair, address(this));

        weth.mint(address(this), 50 ether);
        weth.approve(address(pool), 50 ether);
        assertEq(pool.deposit(50 ether), 50 ether, "minted 50 shares");
        assertEq(pool.lastDepositBlock(address(this)), block.number, "deposit block recorded");

        vm.expectRevert(bytes("same block"));
        pool.withdraw(50 ether);

        vm.roll(block.number + 1);
        uint256 got = pool.withdraw(50 ether);
        assertEq(got, 50 ether, "stake returned next block");
        assertEq(weth.balanceOf(address(this)), 50 ether, "staker holds the stake");
        assertEq(pool.totalShares(), 0, "shares burned");

        pool.seed(HONEST, 1 ether);
        weth.mint(address(this), 99 ether);
        weth.approve(address(pool), 99 ether);
        pool.deposit(99 ether);
        vm.roll(block.number + 1);
        uint256 poolFee = deployer.deployLiquidity(1 ether, 1, 100 ether);
        assertEq(poolFee, 90 ether, "pool fee is 90");
        assertEq(weth.balanceOf(address(pair)), 10 ether, "reserve fee reached the pair");
        assertEq(weth.balanceOf(address(pool)), 190 ether, "pool holds deposits plus the fee");
        assertEq(deployer.deadline(), 1, "launch recorded");
    }
}
