// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoOracle.getLiquidityAmounts
// prices the position from a 1800-second TWAP instead of slot0, as Pashov H-08
// recommended. Everything else is byte-for-byte the vulnerable file, including
// OmoOracleFixed, the Exploit and the attack it runs.
import "../patch/src/test/53326-h-08-omooracle-getliquidityamounts-uses-spot-price-making-it.sol";

// Patch verification for finding 53326 (getLiquidityAmounts uses the spot price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53326-h-08-omooracle-getliquidityamounts-uses-spot-price-making-it_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53326PatchTest is Test {
    /// Same attack, patched oracle: the TWAP still reports 1000 after the spot
    /// doubles, so run() reverts on inflated mint and no extra DEBT is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Debt debt = e.debt();
        OmoOracle oracle = e.oracle();
        PositionManager pm = e.pm();
        Pool pool = e.pool();

        vm.expectRevert(bytes("inflated mint"));
        e.run();

        assertEq(e.minted(), 0, "minted unset after revert");
        assertEq(e.extra(), 0, "extra unset after revert");
        assertEq(debt.balanceOf(address(e)), 0, "exploit holds no DEBT");
        assertEq(debt.balanceOf(address(this)), 0, "attacker received no extra DEBT");

        pool.moveSpot(uint160(uint256(1 << 96) * 2));
        assertEq(oracle.getPositionValue(address(pm), 1, 1000), 1000, "TWAP value stays 1000");
        console2.log("attacker DEBT after blocked run", debt.balanceOf(address(this)));
        console2.log("TWAP position value after spot double", oracle.getPositionValue(address(pm), 1, 1000));
    }

    /// An honest borrow at the fair price still mints 1000, and a later
    /// same-transaction spot move still leaves the TWAP value at 1000.
    function test_patched_honestBorrowStillMintsFairValue() public {
        Debt debt = new Debt();
        Pool pool = new Pool();
        PositionManager pm = new PositionManager(address(pool));
        OmoOracle oracle = new OmoOracle();
        Vault vault = new Vault(address(debt), address(oracle), address(pm));

        (uint256 amount0, uint256 amount1) = oracle.getLiquidityAmounts(address(pm), 1, 1000);
        assertEq(amount0, 500, "fair amount0");
        assertEq(amount1, 500, "fair amount1");
        assertEq(oracle.getPositionValue(address(pm), 1, 1000), 1000, "fair value");

        uint256 minted = vault.borrow();
        assertEq(minted, 1000, "honest mint is 1000");
        assertEq(debt.balanceOf(address(this)), 1000, "borrower received 1000");

        pool.moveSpot(uint160(uint256(1 << 96) * 2));
        assertEq(oracle.getPositionValue(address(pm), 1, 1000), 1000, "TWAP ignores the spot move");
        console2.log("honest mint", minted);
        console2.log("value after spot move", oracle.getPositionValue(address(pm), 1, 1000));
    }
}
