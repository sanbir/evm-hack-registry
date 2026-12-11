// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ZetaBank.stake() first
// commits the caller's dirty EVM balance to the Cosmos ledger, then spends it on
// both ledgers. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, Share, ZetaBank} from
    "../patch/src/test/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp.sol";

// Patch verification for finding 58632 (ZetaChain H-2, dirty EVM state not committed
// before the staking precompile). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/58632-h-2-dirty-evm-state-changes-are-not-committed-before-precomp_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58632PatchTest is Test {
    /// Same attack, patched bank: stake() commits the transfer first, Cosmos shows 0,
    /// and the 100 ZETA stake underflows. The whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ZetaBank bank = e.bank();
        Share share = e.share();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Nothing was staked and no shares exist; the 100 ZETA was never double-counted.
        assertEq(bank.delegated(address(e)), 0, "no delegation");
        assertEq(share.balanceOf(address(e)), 0, "no shares");
        assertEq(bank.cosmosBalance(bank.DEAD()), 0, "rolled back: no dead balance");
        assertEq(e.deadZeta() + e.staked(), 0, "no 200 from 100");
    }

    /// The precise case of the attack outside one transaction: after a 100 ZETA transfer
    /// to 0xdead, staking even 1 wei fails, because the committed balance is 0.
    function test_patched_stakeAfterFullTransferReverts() public {
        Share share = new Share();
        ZetaBank bank = new ZetaBank(share);
        bank.fund(address(this), 100 ether);
        bank.transfer(bank.DEAD(), 100 ether);

        vm.expectRevert(stdError.arithmeticError);
        bank.stake(1);

        assertEq(bank.delegated(address(this)), 0, "no delegation");
        assertEq(share.balanceOf(address(this)), 0, "no shares");
    }

    /// Honest staking still works, also after a partial transfer in the same flow, and the
    /// end-of-transaction commit no longer resurrects the staked coins: liquid + staked
    /// + 0xdead always equals the 100 funded.
    function test_patched_stakeAfterPartialTransferConservesZeta() public {
        Share share = new Share();
        ZetaBank bank = new ZetaBank(share);
        bank.fund(address(this), 100 ether);
        bank.transfer(bank.DEAD(), 30 ether);
        bank.stake(70 ether);
        bank.commit(address(this));

        assertEq(bank.delegated(address(this)), 70 ether, "70 delegated");
        assertEq(share.balanceOf(address(this)), 70 ether, "70 shares");
        assertEq(bank.cosmosBalance(bank.DEAD()), 30 ether, "dead holds the 30 transferred");
        assertEq(bank.cosmosBalance(address(this)), 0, "staker liquid cosmos 0");
        assertEq(bank.evmBalance(address(this)), 0, "staker liquid evm 0");
        assertEq(
            bank.cosmosBalance(address(this)) + bank.delegated(address(this)) + bank.cosmosBalance(bank.DEAD()),
            100 ether,
            "total stays 100"
        );
    }

    /// A plain stake keeps both ledgers in step: 40 staked, 60 liquid on EVM and Cosmos,
    /// before and after the end-of-transaction commit.
    function test_patched_honestStakeKeepsLedgersInStep() public {
        Share share = new Share();
        ZetaBank bank = new ZetaBank(share);
        bank.fund(address(this), 100 ether);
        bank.stake(40 ether);
        assertEq(bank.cosmosBalance(address(this)), 60 ether, "cosmos 60");
        assertEq(bank.evmBalance(address(this)), 60 ether, "evm 60");
        bank.commit(address(this));
        assertEq(bank.cosmosBalance(address(this)), 60 ether, "cosmos still 60 after commit");
        assertEq(bank.delegated(address(this)), 40 ether, "40 delegated");
        assertEq(share.balanceOf(address(this)), 40 ether, "40 shares");
    }
}
