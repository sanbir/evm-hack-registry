// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GnsDiamond.updateTradeSuccess
// passes availableCollateralInDiamond - closingFeeCollateral to handleTradeValueTransfer,
// as the Pashov report's H-03 recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the decrease it runs.
import "../patch/src/test/58130-h-03-decrease-positions-updatetradesuccess-will-use-wrong-av.sol";

// Patch verification for finding 58130 (decrease uses pre-fee availableCollateralInDiamond).
// The control (the vault is under-debited on the original code) is the PoC's own test,
// test/58130-h-03-decrease-positions-updatetradesuccess-will-use-wrong-av_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58130PatchTest is Test {
    uint256 internal constant POSITION = 1000e18;
    uint256 internal constant OTHER = 1000e18;
    uint256 internal constant AVAILABLE = 400e18;
    uint256 internal constant FEE = 40e18;
    uint256 internal constant VAULT_FUND = 1000e18;
    address internal constant TRADER = 0x000000000000000000000000000000000000bEEF;
    address internal constant FEE_SINK = 0x000000000000000000000000000000000000fEee;

    /// Same run, patched diamond: the vault is debited the fair 190 DAI, so the exploit's
    /// check that it was debited only 150 fails and the whole run is rolled back. The same
    /// decrease, replayed on the exploit's own diamond, leaves the other depositors whole.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai token = e.token();
        GTokenVault vault = e.vault();
        GnsDiamond diamond = e.diamond();

        vm.expectRevert(bytes("vault debit"));
        e.run();

        // Rolled back: nobody was credited and nothing was debited.
        assertEq(token.balanceOf(TRADER), 0, "no trader credit");
        assertEq(diamond.vaultDebited(), 0, "no vault debit");
        assertEq(diamond.otherDebited(), 0, "no other-depositor debit");

        // The same decrease (same numbers as run()) on the exploit's patched diamond.
        _fund(token, vault, diamond);
        diamond.updateTradeSuccess(_trade(), _values(550e18, FEE), _answer());

        assertEq(token.balanceOf(TRADER), 550e18, "trader still credited 550");
        assertEq(diamond.availablePassed(), 360e18, "available minus the 40 fee");
        assertEq(diamond.vaultDebited(), 190e18, "vault debited the fair 190");
        assertEq(diamond.vaultDebited(), diamond.fairVaultDebit(), "debit == fair debit");
        assertEq(diamond.otherDebited(), 0, "other depositors debited 0");
        assertEq(token.balanceOf(address(vault)), 810e18, "vault paid 190");
        assertEq(token.balanceOf(address(diamond)), 1600e18, "600 remaining + 1000 other");
        assertEq(token.balanceOf(FEE_SINK), 40e18, "fee sink got the 40 fee");
        console2.log("patched vault debit (DAI wei)", diamond.vaultDebited());
        console2.log("patched other-depositor debit (DAI wei)", diamond.otherDebited());
    }

    /// The patched decrease keeps the diamond whole on the other branches too: a loss-making
    /// close sends only the post-fee surplus to the vault, and a zero-fee close pulls exactly
    /// what it pulled before the fix.
    function test_patched_decreaseKeepsDiamondWhole() public {
        // Loss-making slice: 400 available, 40 fee, 300 sent. 360 - 300 = 60 goes to the vault.
        (Dai token, GTokenVault vault, GnsDiamond diamond) = _fresh();
        diamond.updateTradeSuccess(_trade(), _values(300e18, FEE), _answer());
        assertEq(token.balanceOf(TRADER), 300e18, "loss: trader credited 300");
        assertEq(diamond.vaultDebited(), 0, "loss: no vault pull");
        assertEq(token.balanceOf(address(vault)), 1060e18, "loss: vault receives 60, not 100");
        assertEq(token.balanceOf(address(diamond)), 1600e18, "loss: diamond whole");
        assertEq(diamond.otherDebited(), 0, "loss: other depositors debited 0");

        // Zero closing fee: the corrected input equals the old one, so the pull is unchanged.
        (token, vault, diamond) = _fresh();
        diamond.updateTradeSuccess(_trade(), _values(550e18, 0), _answer());
        assertEq(token.balanceOf(TRADER), 550e18, "no fee: trader credited 550");
        assertEq(diamond.vaultDebited(), 150e18, "no fee: vault debited 550 - 400");
        assertEq(token.balanceOf(address(diamond)), 1600e18, "no fee: diamond whole");
        assertEq(diamond.otherDebited(), 0, "no fee: other depositors debited 0");
        assertEq(diamond.storedCollateral(), POSITION - AVAILABLE, "remaining position stored");
    }

    function _fresh() internal returns (Dai token, GTokenVault vault, GnsDiamond diamond) {
        token = new Dai();
        vault = new GTokenVault(token);
        diamond = new GnsDiamond(token, vault);
        _fund(token, vault, diamond);
    }

    function _fund(Dai token, GTokenVault vault, GnsDiamond diamond) internal {
        token.mint(address(this), POSITION + OTHER + VAULT_FUND);
        token.transfer(address(vault), VAULT_FUND);
        token.approve(address(diamond), POSITION + OTHER);
        diamond.fundPosition(POSITION, OTHER);
    }

    function _trade() internal pure returns (ITradingStorage.Trade memory) {
        return ITradingStorage.Trade({
            user: TRADER,
            index: 1,
            collateralIndex: 1,
            pairIndex: 0,
            collateralAmount: uint120(POSITION),
            leverage: 5_000,
            openPrice: 1e10,
            long: true,
            isCounterTrade: false
        });
    }

    function _values(uint256 sent, uint256 fee)
        internal
        pure
        returns (IUpdatePositionSizeUtils.DecreasePositionSizeValues memory values)
    {
        values.closingFeeCollateral = fee;
        values.newCollateralAmount = POSITION - AVAILABLE;
        values.newLeverage = 5_000;
        values.existingPnlCollateral = int256(sent) - int256(AVAILABLE);
        values.availableCollateralInDiamond = AVAILABLE;
        values.collateralSentToTrader = int256(sent);
    }

    function _answer() internal pure returns (ITradingCallbacks.AggregatorAnswer memory) {
        return ITradingCallbacks.AggregatorAnswer({orderId: 1, current: 1.1e10, price: 1.1e10});
    }
}
