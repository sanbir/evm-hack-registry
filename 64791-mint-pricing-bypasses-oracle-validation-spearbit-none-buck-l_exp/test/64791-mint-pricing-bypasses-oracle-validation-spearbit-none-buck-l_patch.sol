// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleAdapter._fetchPriceView
// reads both feeds and, when both are fresh, requires them to agree within
// MAX_DEVIATION_BPS (2%) before returning Redstone. Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l.sol";

// Patch verification for finding 64791 (mint pricing bypasses oracle validation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64791-mint-pricing-bypasses-oracle-validation-spearbit-none-buck-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64791PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched adapter: Redstone (1e18) and Pyth (2e18) are both fresh but
    /// 50% apart, so latestPrice reverts and the mint never prices off the low feed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 cap = e.cap();
        Erc20 usdc = e.usdc();
        LiquidityWindow window = e.window();
        OracleAdapter oracle = e.oracle();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ORACLE_DIVERGENCE"));
        e.run();

        // Nothing was minted and no USDC moved.
        assertEq(e.minted(), 0, "minted");
        assertEq(cap.totalSupply(), 0, "cap supply");
        assertEq(cap.balanceOf(ATTACKER), 0, "attacker cap");
        assertEq(usdc.balanceOf(address(window)), 0, "window usdc");

        // The adapter itself refuses to price while the fresh feeds disagree.
        vm.expectRevert(bytes("ORACLE_DIVERGENCE"));
        oracle.latestPrice();

        console2.log("patched minted", e.minted());
        console2.log("patched cap supply", cap.totalSupply());
    }

    /// Feeds that agree within 2%: mint still prices off Redstone, as before.
    function test_patched_mintWorksWhenFeedsAgree() public {
        Erc20 cap = new Erc20("Buck Cap", "CAP");
        Erc20 usdc = new Erc20("USD Coin", "USDC");
        OracleAdapter oracle = new OracleAdapter(1 ether, 1.01 ether);
        LiquidityWindow window = new LiquidityWindow(usdc, cap, IOracle(address(oracle)));

        (uint256 price,) = oracle.latestPrice();
        assertEq(price, 1 ether, "redstone price used");

        usdc.mint(address(this), 100 ether);
        usdc.approve(address(window), 100 ether);
        uint256 minted = window.mint(100 ether);

        assertEq(minted, 100 ether, "mint at 1e18");
        assertEq(cap.balanceOf(address(this)), 100 ether, "cap balance");
        assertEq(usdc.balanceOf(address(window)), 100 ether, "window usdc");

        console2.log("agreeing feeds price", price);
        console2.log("agreeing feeds minted", minted);
    }

    /// Both feeds at the oracle price of 2e18: 100 USDC mints the 50 CAP the oracle allows.
    function test_patched_mintAtOraclePrice() public {
        Erc20 cap = new Erc20("Buck Cap", "CAP");
        Erc20 usdc = new Erc20("USD Coin", "USDC");
        OracleAdapter oracle = new OracleAdapter(2 ether, 2 ether);
        LiquidityWindow window = new LiquidityWindow(usdc, cap, IOracle(address(oracle)));

        usdc.mint(address(this), 100 ether);
        usdc.approve(address(window), 100 ether);
        uint256 minted = window.mint(100 ether);

        assertEq(minted, 50 ether, "mint at 2e18");
        assertEq(cap.balanceOf(address(this)), 50 ether, "cap balance");

        console2.log("oracle price minted", minted);
    }
}
