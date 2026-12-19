// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mintDefault passes
// the order through computeCollateralOrlvlUSDAmount before _mint, the call Level
// added in commit 532771c9. Everything else is the vulnerable file, including
// mintDefaultFixed, the Exploit, and the attack it runs.
import "../patch/src/test/42042-missing-call-to-computecollateralorlvlusdamount-in-levelmint.sol";

// Patch verification for finding 42042 (mintDefault skips the reprice).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42042-missing-call-to-computecollateralorlvlusdamount-in-levelmint_exp.sol.
//
// Run offline: forge test --offline -vv
contract LevelMintDefaultPatchTest is Test {
    /// Same attack, patched mintDefault: the order is repriced to 100 collateral,
    /// the minter holds 1 wei, and the pull underflows. The reserve is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.collateral().balanceOf(address(e)), 1, "started with 1 wei");
        assertEq(e.collateral().balanceOf(address(e.minting())), 100 ether, "honest reserve posted");
        assertEq(e.lvlusd().balanceOf(address(e)), 0, "no lvlUSD yet");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(e.collateral().balanceOf(address(e)), 1, "attacker still has 1 wei");
        assertEq(e.collateral().balanceOf(address(e.minting())), 100 ether, "reserve intact");
        assertEq(e.lvlusd().balanceOf(address(e)), 0, "no unbacked lvlUSD");
        assertEq(e.lvlusd().balanceOf(address(e.reserve())), 100 ether, "honest lvlUSD intact");
    }

    /// An honest minter still mints and redeems 1:1, and an order whose offered
    /// collateral differs from the lvlUSD amount is pulled at the recomputed amount.
    function test_patched_honestMintAndRedeem() public {
        Collateral collateral = new Collateral();
        LvlUSD lvlusd = new LvlUSD();
        LevelMinting minting = new LevelMinting(collateral, lvlusd);
        minting.setMinter(address(this), true);
        collateral.mint(address(this), 150 ether);
        collateral.approve(address(minting), type(uint256).max);

        minting.mintDefault(
            LevelMinting.Order({benefactor: address(this), collateral_amount: 100 ether, lvlusd_amount: 100 ether})
        );
        assertEq(lvlusd.balanceOf(address(this)), 100 ether, "1:1 mint");
        assertEq(collateral.balanceOf(address(minting)), 100 ether, "100 posted");
        assertEq(collateral.balanceOf(address(this)), 50 ether, "paid 100");

        minting.mintDefault(
            LevelMinting.Order({benefactor: address(this), collateral_amount: 40 ether, lvlusd_amount: 20 ether})
        );
        assertEq(lvlusd.balanceOf(address(this)), 120 ether, "second mint");
        assertEq(collateral.balanceOf(address(minting)), 120 ether, "pulled 20, not the offered 40");
        assertEq(collateral.balanceOf(address(this)), 30 ether, "wallet after reprice");

        uint256 paid = minting.redeem(120 ether);
        assertEq(paid, 120 ether, "full redeem");
        assertEq(collateral.balanceOf(address(this)), 150 ether, "collateral returned");
        assertEq(lvlusd.balanceOf(address(this)), 0, "lvlUSD burned");
        assertEq(collateral.balanceOf(address(minting)), 0, "reserve empty");
    }
}
