// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): toNominal returns
// convertToAssets and toReal returns convertToShares, the swap Burve shipped in
// commit c14995d. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import {
    Exploit,
    E4626ViewAdjustor,
    LstVault,
    PoolManager,
    MiniERC20
} from "../patch/src/test/56951-burve-incorrect-implementation-of-erc4626viewadjustor.sol";

// Patch verification for finding 56951 (reversed ERC4626ViewAdjustor conversions).
// The control (the user is charged 110e18 on the original code) is the PoC's own
// test, test/56951-burve-incorrect-implementation-of-erc4626viewadjustor_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56951PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant VALUE = 100e18;

    /// Same attack, patched adjustor: toReal returns the fair share amount, so the
    /// PoC's require(userPaid == 110e18) fails and the overpayment is never credited.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniERC20 share = e.share();
        PoolManager pool = e.pool();
        LstVault lst = e.lst();

        vm.expectRevert(bytes("toReal did not return the inflated convertToAssets amount"));
        e.run();

        // run() rolled back: the harm sink was never credited.
        assertEq(share.balanceOf(SINK), 0, "harm sink credited");
        assertEq(share.balanceOf(address(pool)), 0, "pool received shares");
        assertEq(share.balanceOf(address(e)), 0, "user shares moved");

        // Same deposit path the exploit uses, without the PoC's buggy-value check:
        // the user is charged convertToShares(100e18), not 110e18.
        share.mint(address(e), 1000e18);
        vm.prank(address(e));
        share.approve(address(pool), type(uint256).max);
        uint256 balBefore = share.balanceOf(address(e));
        vm.prank(address(e));
        uint256 paid = pool.addValueSingle(address(lst), share, VALUE);
        uint256 fair = lst.convertToShares(VALUE);
        assertEq(paid, fair, "patched toReal must charge convertToShares");
        assertEq(balBefore - share.balanceOf(address(e)), fair, "user overpaid");
        assertEq(share.balanceOf(address(pool)), fair, "pool holds more than the fair pull");
        assertLt(paid, 110e18, "still charging the inflated convertToAssets amount");
        assertEq(share.balanceOf(SINK), 0, "harm sink credited after fair deposit");
    }

    /// Honest conversions and a single-token deposit still work and round-trip.
    function test_patched_conversionsAndDepositStillWork() public {
        MiniERC20 weth = new MiniERC20("Wrapped Ether", "WETH");
        MiniERC20 share = new MiniERC20("Liquid Staked ETH 4626", "stETH4626");
        LstVault lst = new LstVault(address(weth), share);
        E4626ViewAdjustor adjustor = new E4626ViewAdjustor(address(weth));
        PoolManager pool = new PoolManager(adjustor);

        uint256 nominal = adjustor.toNominal(address(lst), 100e18, false);
        assertEq(nominal, lst.convertToAssets(100e18), "toNominal is convertToAssets");
        assertEq(nominal, 110e18, "100 shares -> 110 assets at 1.1x");

        uint256 real = adjustor.toReal(address(lst), 100e18, false);
        assertEq(real, lst.convertToShares(100e18), "toReal is convertToShares");
        assertEq(real, uint256(100e18 * 10) / 11, "100 assets -> ~90.91 shares");

        // Round-trip: shares -> nominal -> shares recovers the original amount
        // up to the vault's integer rounding.
        uint256 back = adjustor.toReal(address(lst), nominal, false);
        assertEq(back, lst.convertToShares(lst.convertToAssets(100e18)), "round trip");

        share.mint(address(this), 1000e18);
        share.approve(address(pool), type(uint256).max);
        uint256 paid = pool.addValueSingle(address(lst), share, VALUE);
        assertEq(paid, real, "honest deposit charged toReal");
        assertEq(share.balanceOf(address(this)), 1000e18 - real, "user kept the rest");
        assertEq(share.balanceOf(address(pool)), real, "pool received the fair shares");
        assertEq(adjustor.assetToken(), address(weth), "asset token unchanged");
    }
}
