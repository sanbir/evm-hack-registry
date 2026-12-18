// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UniswapV3OracleWrapper only
// values positions of pools on a governance-curated whitelist (the Code4rena H-05
// recommendation). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr.sol";

// Patch verification for finding 15978 (ParaSpace H-05, low-TVL Uniswap V3 pool as collateral).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr_exp.sol.
//
// Run offline: cd 15978-h-05-attacker-can-manipulate-low-tvl-uniswap-v3-pool-to-borr_exp && forge test --offline -vv
contract LowTvlPoolCollateralPatchTest is Test {
    address constant GOV = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched oracle: the attacker's freshly created pool is not whitelisted,
    /// so pricing its position reverts and nothing can be borrowed against it.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 dai = exploit.dai();
        LendingPool lending = exploit.lending();
        UniswapV3OracleWrapper oracle = exploit.oracle();
        assertEq(dai.balanceOf(address(lending)), 3_000_000 ether, "setup: lending inventory");
        assertFalse(oracle.whitelistedPool(address(exploit.pool())), "setup: attacker pool not whitelisted");

        vm.expectRevert(bytes("pool not whitelisted"));
        exploit.run();

        // Nothing was borrowed: the lending pool keeps all 3,000,000 DAI and books no debt.
        assertEq(dai.balanceOf(address(lending)), 3_000_000 ether, "lending pool intact");
        assertEq(dai.balanceOf(address(exploit)), 0, "attacker got no DAI");
        assertEq(lending.debt(address(exploit)), 0, "no debt booked");
        console.log("lending DAI after attack:", dai.balanceOf(address(lending)) / 1e18);
    }

    /// The deployer of the wrapper (here: the attacker's Exploit) cannot whitelist its own pool.
    function test_patched_onlyGovernanceCanWhitelist() public {
        Exploit exploit = new Exploit();
        UniswapV3OracleWrapper oracle = exploit.oracle();
        address pool = address(exploit.pool());

        vm.prank(address(exploit));
        vm.expectRevert(bytes("only governance"));
        oracle.setPoolWhitelisted(pool, true);

        vm.expectRevert(bytes("only governance"));
        oracle.setPoolWhitelisted(pool, true);

        vm.prank(GOV);
        oracle.setPoolWhitelisted(pool, true);
        assertTrue(oracle.whitelistedPool(pool), "governance can whitelist");
    }

    /// Honest flow: a governance-approved pool's position is valued as before
    /// (amounts x external prices) and its owner can borrow up to that value.
    function test_patched_whitelistedPoolStillValuedAndBorrowable() public {
        MockERC20 usdc = new MockERC20("USDC", 18);
        MockERC20 usdt = new MockERC20("USDT", 18);
        MockERC20 dai = new MockERC20("DAI", 18);
        LowTvlPool pool = new LowTvlPool(usdc, usdt);
        UniswapV3OracleWrapper oracle = new UniswapV3OracleWrapper(pool, 1e18, 1e18, 18, 18);
        LendingPool lending = new LendingPool(oracle, dai);

        usdc.mint(address(this), 500_000 ether);
        usdt.mint(address(this), 500_000 ether);
        usdc.approve(address(pool), type(uint256).max);
        usdt.approve(address(pool), type(uint256).max);
        pool.seed(500_000 ether, 500_000 ether);
        dai.mint(address(lending), 2_000_000 ether);

        vm.prank(GOV);
        oracle.setPoolWhitelisted(address(pool), true);

        assertEq(oracle.getTokenPrice(1), 1_000_000 ether, "position valued at $1,000,000");

        lending.depositNFT(address(this));
        assertEq(lending.collateralValue(address(this)), 1_000_000 ether, "collateral value");
        lending.borrow(address(this), 600_000 ether);
        assertEq(dai.balanceOf(address(this)), 600_000 ether, "borrowed 600k DAI");
        assertEq(lending.debt(address(this)), 600_000 ether, "debt booked");

        vm.expectRevert(bytes("LTV"));
        lending.borrow(address(this), 400_001 ether);
    }
}
