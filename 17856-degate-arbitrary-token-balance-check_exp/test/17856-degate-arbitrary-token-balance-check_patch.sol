// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ExchangeV3.deposit credits
// the balance change it actually measured (physicalBalance - beforeBalance) for every
// token, instead of the nominal amount unless an owner-set checkBalance flag is on.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and run().
import "../patch/src/test/17856-degate-arbitrary-token-balance-check.sol";

// Patch verification for finding 17856 (DeGate, TOB-DeGate-4: a newly added
// deflationary token is credited at its nominal amount, so the credit cannot be withdrawn).
// The control (the harm happens on the original code) is the PoC's own test,
// test/17856-degate-arbitrary-token-balance-check_exp.sol.
//
// Run offline: forge test --offline -vv
contract ArbitraryTokenIntegrationPatchTest is Test {
    /// Same run, patched exchange: the 100-token deposit of a freshly added token is
    /// credited at the 90 that arrived, so the exploit's check that it was credited 100
    /// fails and the whole run is rolled back. No under-collateralized credit exists.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ExchangeV3 exchange = exploit.exchange();

        vm.expectRevert(bytes("deposit was not credited"));
        exploit.run();

        // The run was rolled back: nothing credited, nothing held, nothing locked.
        assertEq(exchange.creditedBalance(), 0, "no credit left behind");
        assertEq(exchange.physicalBalance(), 0, "no balance left behind");
        assertFalse(exploit.withdrawalBlocked(), "no locked withdrawal");
        assertFalse(exploit.confirmed(), "harm not reached");

        // The same steps outside run(): the credit now equals what the exchange holds.
        address arbitraryToken = address(0xBEEF);
        exchange.addToken(arbitraryToken);
        exchange.deposit(arbitraryToken, 100);
        assertEq(exchange.creditedBalance(), 90, "credited what arrived");
        assertEq(exchange.physicalBalance(), 90, "90 arrived");
        assertEq(exchange.creditedBalance(), exchange.physicalBalance(), "fully backed");
        console2.log("patched credit for a 100 deposit", exchange.creditedBalance());
    }

    /// The exchange still works: every credited unit can be withdrawn, with or without
    /// the owner's strict checkBalance flag, and the books stay balanced.
    function test_patched_creditedDepositIsWithdrawable() public {
        ExchangeV3 exchange = new ExchangeV3();
        address token = address(0xBEEF);
        exchange.addToken(token);

        exchange.deposit(token, 100);
        exchange.deposit(token, 50);
        assertEq(exchange.creditedBalance(), 135, "90 + 45 credited");
        assertEq(exchange.physicalBalance(), 135, "90 + 45 held");

        // The whole credit can be withdrawn, leaving nothing stranded.
        exchange.withdraw(135);
        assertEq(exchange.creditedBalance(), 0, "credit fully withdrawn");
        assertEq(exchange.physicalBalance(), 0, "balance fully withdrawn");

        // The owner's strict per-token check still rejects a short transfer outright.
        address strictToken = address(0xCAFE);
        exchange.setCheckBalance(strictToken, true);
        vm.expectRevert(bytes("balance check"));
        exchange.deposit(strictToken, 100);
        assertEq(exchange.creditedBalance(), 0, "strict token credited nothing");
    }
}
