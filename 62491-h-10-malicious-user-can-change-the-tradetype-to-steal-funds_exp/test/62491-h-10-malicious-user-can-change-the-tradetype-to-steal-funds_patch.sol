// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YieldVault.executeRedemption
// builds the redemption Trade with a hardcoded TradeType.EXACT_IN_SINGLE instead of the
// caller's t.tradeType, the fix Notional shipped in notional-v4 PR #18. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    MiniToken,
    DEX,
    YieldVault,
    TradeParams,
    TradeType
} from "../patch/src/test/62491-h-10-malicious-user-can-change-the-tradetype-to-steal-funds.sol";

// Patch verification for finding 62491 (caller-controlled TradeType in
// _executeRedemptionTrades). The control (the attack succeeds on the original code)
// is the PoC's own test, test/62491-h-10-malicious-user-can-change-the-tradetype-to-steal-funds_exp.sol.
//
// Run locally (no fork): forge test --offline -vv
contract TradeTypePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant PRICE = 100e18; // 1 asset = 100 sell token
    uint256 internal constant VAULT_SELL_RESERVE = 100_000 ether;
    uint256 internal constant EXIT_BALANCE = 1000 ether;

    /// Same attack, patched vault: the EXACT_OUT_SINGLE the redeemer asks for is ignored,
    /// so the 1000 exit balance is sold as an exact input and buys only the fair 10 asset.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        MiniToken sell = e.sell();
        MiniToken asset = e.asset();
        address vault = address(e.vault());
        address dex = address(e.dex());

        emit log_named_decimal_uint("patched redemption asset out", e.exploitOut(), 18);
        emit log_named_decimal_uint("vault DAI spent             ", e.vaultSellDrained(), 18);

        // The redeemer gets only what an honest EXACT_IN sale of the exit balance gives.
        assertEq(e.exploitOut(), e.fairOut(), "patched yield == fair EXACT_IN yield");
        assertEq(e.exploitOut(), 10 ether, "10 asset, not 1000");
        assertEq(asset.balanceOf(ATTACKER), 10 ether, "attacker receives only the fair 10 asset");

        // The vault's reserves are not drained: only the 1000 exit balance was sold.
        assertEq(e.vaultSellDrained(), EXIT_BALANCE, "only the exit balance left the vault");
        assertEq(sell.balanceOf(vault), VAULT_SELL_RESERVE - EXIT_BALANCE, "vault keeps 99,000 DAI");
        assertEq(asset.balanceOf(dex), 2000 ether - 10 ether, "DEX paid out only 10 asset");
    }

    /// The patched vault still serves honest redeemers: asset exit balances pass through,
    /// non-asset exit balances are sold in full (EXACT_IN) and the proceeds go to the caller.
    function test_patched_honestRedemptionStillWorks() public {
        MiniToken sell = new MiniToken("DAI");
        MiniToken asset = new MiniToken("WBTC");
        DEX dex = new DEX(sell, asset, PRICE);
        YieldVault vault = new YieldVault(asset, sell, dex);

        // The pool exit left 2,500 DAI and 3 asset on the vault; DEX has asset liquidity.
        sell.mint(address(vault), 2500 ether);
        asset.mint(address(vault), 3 ether);
        asset.mint(address(dex), 2000 ether);

        MiniToken[] memory tokens = new MiniToken[](2);
        tokens[0] = asset;
        tokens[1] = sell;
        uint256[] memory exitBalances = new uint256[](2);
        exitBalances[0] = 3 ether;
        exitBalances[1] = 2500 ether;
        TradeParams[] memory trades = new TradeParams[](2);
        trades[1] = TradeParams({
            tradeType: TradeType.EXACT_IN_SINGLE,
            minPurchaseAmount: 0,
            dexId: 0,
            exchangeData: ""
        });

        address redeemer = makeAddr("redeemer");
        vm.prank(redeemer);
        uint256 out = vault.executeRedemption(tokens, exitBalances, trades);

        // 3 asset passed through + 2500 DAI / 100 = 25 asset bought.
        assertEq(out, 28 ether, "3 asset + 25 asset from selling 2500 DAI");
        assertEq(asset.balanceOf(redeemer), 28 ether, "redeemer receives the proceeds");
        assertEq(sell.balanceOf(address(vault)), 0, "the whole DAI exit balance was sold");
        assertEq(sell.balanceOf(address(dex)), 2500 ether, "DEX received exactly the exit balance");
    }
}
