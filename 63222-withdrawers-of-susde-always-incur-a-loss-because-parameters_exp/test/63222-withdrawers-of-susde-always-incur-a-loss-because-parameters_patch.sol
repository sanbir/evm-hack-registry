// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Tranche._withdraw passes
// (tokenAssets, baseAssets) to cdo.withdraw, the order StrataCDO/Strategy expect -- the fix
// Strata shipped in contracts-tranches commit 31d9b72. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters.sol";

// Patch verification for finding 63222 (inverted Tranche -> CDO withdraw arguments).
// The control (the loss happens on the original code) is the PoC's own test,
// test/63222-withdrawers-of-susde-always-incur-a-loss-because-parameters_exp.sol.
//
// Run offline: forge test --offline -vv
contract StrataInvertedParamsPatchTest is Test {
    /// Bootstrap sUSDe at a 1.5 USDe rate exactly as Exploit.run() does and hand this test
    /// contract 100 sUSDe (worth 150 USDe). The 1000 bootstrap sUSDe stay with this contract.
    function _setupRate(Exploit e) internal returns (MockSUSDe sUSDe, Tranche tranche, Strategy strategy) {
        MockERC20 usde = e.usde();
        sUSDe = e.sUSDe();
        tranche = e.tranche();
        strategy = e.strategy();

        usde.mint(address(this), 1000 ether);
        usde.approve(address(sUSDe), type(uint256).max);
        sUSDe.deposit(1000 ether, address(this));
        usde.mint(address(sUSDe), 500 ether); // rate -> 1.5
        usde.mint(address(this), 150 ether);
        sUSDe.deposit(150 ether, address(this)); // +100 sUSDe
        sUSDe.transfer(address(0xB0B), 1000 ether); // keep exactly 100 sUSDe, as the run does
        assertEq(sUSDe.balanceOf(address(this)), 100 ether, "setup: 100 sUSDe");
        assertEq(sUSDe.convertToAssets(100 ether), 150 ether, "setup: rate 1.5");
        sUSDe.approve(address(tranche), type(uint256).max);
    }

    /// Same run, patched Tranche: the 100 sUSDe withdrawal pays out 100 sUSDe, so the run's
    /// check that the user received less (`should receive less sUSDe`) reverts and nothing is
    /// lost. Replaying the same deposit/withdraw by hand shows the full 100 sUSDe come back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("should receive less sUSDe"));
        e.run();

        // The run was rolled back: no tranche shares outstanding, nothing parked in the Strategy.
        assertEq(e.tranche().totalSupply(), 0, "no JRT outstanding");
        assertEq(e.sUSDe().balanceOf(address(e.strategy())), 0, "strategy empty");

        // Replay the victim's steps on the same deployment.
        (MockSUSDe sUSDe, Tranche tranche, Strategy strategy) = _setupRate(e);
        tranche.deposit(address(sUSDe), 100 ether, address(this));
        assertEq(tranche.balanceOf(address(this)), 150 ether, "150 JRT minted");

        tranche.withdraw(address(sUSDe), 100 ether, address(this), address(this));
        uint256 got = sUSDe.balanceOf(address(this));
        emit log_named_decimal_uint("sUSDe received for a 100 sUSDe withdrawal", got, 18);
        emit log_named_decimal_uint("USDe value received", sUSDe.convertToAssets(got), 18);

        assertEq(got, 100 ether, "full 100 sUSDe paid, not ~66.67");
        assertEq(sUSDe.convertToAssets(got), 150 ether, "150 USDe of value for 150 JRT burned");
        assertEq(tranche.balanceOf(address(this)), 0, "150 JRT burned");
        assertEq(sUSDe.balanceOf(address(strategy)), 0, "strategy paid out everything it held");
    }

    /// Honest partial withdrawals: each pays exactly the requested sUSDe and burns shares
    /// worth exactly its USDe value.
    function test_patched_partialWithdrawalsPayRequestedSUSDe() public {
        Exploit e = new Exploit();
        (MockSUSDe sUSDe, Tranche tranche, Strategy strategy) = _setupRate(e);
        tranche.deposit(address(sUSDe), 100 ether, address(this));
        assertEq(tranche.balanceOf(address(this)), 150 ether, "150 JRT minted");

        address alice = address(0xA11CE);
        tranche.withdraw(address(sUSDe), 40 ether, alice, address(this));
        assertEq(sUSDe.balanceOf(alice), 40 ether, "first withdrawal: 40 sUSDe");
        assertEq(tranche.balanceOf(address(this)), 90 ether, "60 JRT burned for 60 USDe of value");

        tranche.withdraw(address(sUSDe), 60 ether, alice, address(this));
        assertEq(sUSDe.balanceOf(alice), 100 ether, "second withdrawal: 60 sUSDe");
        assertEq(tranche.balanceOf(address(this)), 0, "all JRT burned");
        assertEq(tranche.totalSupply(), 0, "no JRT outstanding");
        assertEq(sUSDe.balanceOf(address(strategy)), 0, "strategy fully paid out");
    }
}
