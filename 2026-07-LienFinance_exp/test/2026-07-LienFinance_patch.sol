// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BondMaker.registerNewBond
// rejects a bond whose payoff is not covered by its ETH collateral, and mintBond locks
// that collateral for every bond minted. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/2026-07-LienFinance.sol";

// Patch verification for the Lien Finance drain (Ethereum, 2026-07).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/2026-07-LienFinance_exp.sol (test_exploit_craftedBondPayoff_drainsLpUsdc).
//
// Run offline: forge test --offline -vv
contract LienFinancePatchTest is Test {
    uint256 internal constant LP_USDC = 542144628604; // the LP's USDC in the PoC (6-dp)
    uint256 internal constant ETH_PRICE = 187042764678; // the PoC's honest ETH/USD feed (8-dp)

    /// Same attack, patched BondMaker: the crafted bond (payoff worth the LP's whole USDC,
    /// zero collateral) cannot be registered, so nothing is minted, priced or paid out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniUSDC usdc = e.usdc();
        address lp = address(e.lp());
        assertEq(usdc.balanceOf(lp), LP_USDC, "setup: LP funded");

        vm.expectRevert(bytes("payoff exceeds collateral"));
        e.run();

        assertEq(usdc.balanceOf(lp), LP_USDC, "LP keeps all its USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got no USDC");
        assertEq(e.profit(), 0, "no profit");
        assertEq(e.bondMaker().nextId(), 0, "no bond registered");
    }

    /// Variant: declaring enough collateral at registration does not help, because the
    /// collateral must actually be deposited when the bond is minted.
    function test_patched_unbackedMintReverts() public {
        Exploit e = new Exploit();
        BondMaker bm = e.bondMaker();
        uint256 pricerValue = LP_USDC * 1e8 / ETH_PRICE; // the exploit's crafted payoff
        uint256 id = bm.registerNewBond(pricerValue, pricerValue * 1e12);

        vm.expectRevert(bytes("collateral not deposited"));
        bm.mintBond(id, 1);
        assertEq(bm.bondBalance(id, address(this)), 0, "no unbacked bond minted");
    }

    /// Honest flow still works: a bond whose 1-ETH payoff is backed by 1 ETH of collateral
    /// is registered, minted against the deposit and sold to the OTC pool at the oracle
    /// value, paid out of the LP's allowance.
    function test_patched_backedBondTradesAtFairValue() public {
        Exploit e = new Exploit();
        BondMaker bm = e.bondMaker();
        GeneralizedDotc dotc = e.dotc();
        MiniUSDC usdc = e.usdc();
        vm.deal(address(this), 2 ether);

        uint256 id = bm.registerNewBond(1e6, 1 ether); // payoff 1 ETH (6-dp), collateral 1 ETH
        bm.mintBond{value: 2 ether}(id, 2);
        assertEq(bm.bondBalance(id, address(this)), 2, "2 bonds minted");
        assertEq(address(bm).balance, 2 ether, "collateral locked in BondMaker");

        assertEq(dotc.calcRateBondToErc20(id), 1870427646, "1 bond = 1,870.43 USDC at the honest feed");
        bm.transferBond(id, address(dotc), 2);
        uint256 out = dotc.swapBondToUsdc(id, 2);
        assertEq(out, 2 * 1870427646, "paid the fair value of 2 ETH");
        assertEq(usdc.balanceOf(address(this)), out, "seller received USDC");
        assertEq(usdc.balanceOf(address(e.lp())), LP_USDC - out, "LP paid only for backed bonds");
        assertEq(bm.bondBalance(id, address(dotc)), 2, "pool holds the backed bonds");
    }
}
