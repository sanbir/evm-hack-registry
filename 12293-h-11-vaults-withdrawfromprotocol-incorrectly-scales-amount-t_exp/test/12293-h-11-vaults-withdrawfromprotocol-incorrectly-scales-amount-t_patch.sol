// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ProtocolInfoS carries the
// underlying token's scale (10**underlying decimals), the Controller fills it in, and
// DerbyVault.withdrawFromProtocol converts the vault-currency amount with it instead of
// the LP token's uScale. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the withdrawal it requests.
import {
    Exploit,
    MockERC20,
    MockCToken,
    CompoundProvider,
    Controller,
    DerbyVault
} from "../patch/src/test/12293-h-11-vaults-withdrawfromprotocol-incorrectly-scales-amount-t.sol";

// Patch verification for finding 12293 (Derby Vault.withdrawFromProtocol scales by LP decimals).
// The control (the 100x pull on the original code) is the PoC's own test,
// test/12293-h-11-vaults-withdrawfromprotocol-incorrectly-scales-amount-t_exp.sol.
//
// Run: forge test --offline -vv
contract Finding12293PatchTest is Test {
    uint256 constant POSITION = 200_000_000 * 1e6; // 2e14 raw cUSDC on the vault
    uint256 constant REQUEST = 1_000_000 * 1e6; // 1e12 raw = 1000000 USDC

    /// Same attack, patched code: the Exploit's run() asserts the 1e14 scaled amount and
    /// now reverts with "scaled". The same withdrawal, sent straight to the patched vault,
    /// pulls exactly the 1000000 USDC asked for and leaves 199000000 in Compound.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DerbyVault vault = e.vault();
        MockERC20 usdc = e.usdc();
        MockCToken cusdc = e.cusdc();

        vm.expectRevert(bytes("scaled"));
        e.run();

        // The reverted run moved nothing.
        assertEq(cusdc.balanceOf(address(vault)), POSITION, "Compound position untouched");
        assertEq(usdc.balanceOf(address(vault)), 0, "no USDC pulled");

        // The same withdrawFromProtocol(0, 1e12) the exploit makes, without its assertions.
        vault.withdrawFromProtocol(0, REQUEST);

        emit log_named_uint("patched scaled amount", vault.lastScaled());
        emit log_named_uint("patched USDC received", vault.lastReceived());
        emit log_named_uint("patched cUSDC left", cusdc.balanceOf(address(vault)));

        assertEq(vault.lastScaled(), REQUEST, "amount stays 1e12 (USDC decimals)");
        assertEq(vault.lastShares(), REQUEST, "1e12 cUSDC shares at the 1.0 rate");
        assertEq(vault.lastReceived(), REQUEST, "vault receives 1000000 USDC, not 100000000");
        assertEq(usdc.balanceOf(address(vault)), REQUEST, "idle USDC is the request");
        assertEq(cusdc.balanceOf(address(vault)), POSITION - REQUEST, "199000000 USDC stays in Compound");
    }

    /// Honest withdrawals with other decimals and a non-1.0 exchange rate return exactly
    /// the requested underlying amount.
    function test_patched_withdrawReturnsRequestedUnderlying() public {
        // (a) 18-decimal underlying (DAI-like) behind an 8-decimal cToken, 1.0 rate = 10**(10+18).
        {
            MockERC20 dai = new MockERC20("Dai", "DAI", 18);
            MockCToken cdai = new MockCToken(address(dai), 10 ** 28);
            CompoundProvider provider = new CompoundProvider();
            Controller controller = new Controller(address(cdai), address(provider), address(dai), 10 ** 8);
            DerbyVault vault = new DerbyVault(address(controller), address(dai), 10 ** 18);
            dai.mint(address(cdai), 5_000e18);
            cdai.mintShares(address(vault), 5_000e18);

            vault.withdrawFromProtocol(0, 1_000e18);

            emit log_named_uint("DAI received", vault.lastReceived());
            assertEq(vault.lastScaled(), 1_000e18, "DAI amount unscaled");
            assertEq(vault.lastReceived(), 1_000e18, "1000 DAI received");
            assertEq(dai.balanceOf(address(vault)), 1_000e18, "idle DAI");
            assertEq(cdai.balanceOf(address(vault)), 4_000e18, "4000 DAI of cDAI left");
        }
        // (b) USDC with cUSDC worth 2 USDC per raw unit (rate 2e16): half the shares are burned.
        {
            MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
            MockCToken cusdc = new MockCToken(address(usdc), 2 * 10 ** 16);
            CompoundProvider provider = new CompoundProvider();
            Controller controller = new Controller(address(cusdc), address(provider), address(usdc), 10 ** 8);
            DerbyVault vault = new DerbyVault(address(controller), address(usdc), 10 ** 6);
            usdc.mint(address(cusdc), 2 * POSITION);
            cusdc.mintShares(address(vault), POSITION);

            vault.withdrawFromProtocol(0, REQUEST);

            emit log_named_uint("USDC received at rate 2.0", vault.lastReceived());
            assertEq(vault.lastShares(), REQUEST / 2, "5e11 cUSDC burned");
            assertEq(vault.lastReceived(), REQUEST, "1000000 USDC received");
            assertEq(cusdc.balanceOf(address(vault)), POSITION - REQUEST / 2, "rest of the position kept");
        }
    }
}
