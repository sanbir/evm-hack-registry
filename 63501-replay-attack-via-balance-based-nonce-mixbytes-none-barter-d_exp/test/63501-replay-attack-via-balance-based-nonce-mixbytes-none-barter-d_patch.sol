// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperpositionVault.swap()
// marks each signed order hash as used before settling and rejects an order it has
// already filled. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {
    Exploit,
    SuperpositionVault,
    MakerWallet,
    MiniToken,
    Order,
    hashOrder
} from "../patch/src/test/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d.sol";

// Patch verification for finding 63501 (replay via balance-based nonce, Barter DAO Superposition).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract BalanceNonceReplayPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant FILL = 100 ether;
    uint256 internal constant PRICE = 100 ether;

    MiniToken internal makerToken;
    MiniToken internal takerToken;
    MakerWallet internal maker;
    SuperpositionVault internal vault;

    function _order(uint256 deadline) internal view returns (Order memory) {
        return Order({
            maker: address(maker),
            makerToken: makerToken,
            takerToken: takerToken,
            makerAmount: FILL,
            takerAmount: PRICE,
            nonceBalance: FILL,
            deadline: deadline
        });
    }

    function _deployMarket() internal {
        makerToken = new MiniToken("Superposition Maker", "STOLEN-MAKER");
        takerToken = new MiniToken("Taker USD", "TAKER");
        maker = new MakerWallet(); // this test is the maker's owner
        vault = new SuperpositionVault();
        maker.approveToken(makerToken, address(vault), type(uint256).max);
        // this test contract is the taker
        takerToken.mint(address(this), 2 * PRICE);
        takerToken.approve(address(vault), type(uint256).max);
    }

    /// Same attack, patched vault: the replay of the already-filled order reverts with
    /// OrderAlreadyUsed, which rolls back the whole run(). The attacker ends with nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken mt = e.makerToken();
        Order memory order = Order({
            maker: address(e.maker()),
            makerToken: mt,
            takerToken: e.takerToken(),
            makerAmount: FILL,
            takerAmount: PRICE,
            nonceBalance: FILL,
            deadline: type(uint256).max
        });
        bytes32 orderHash = hashOrder(order);

        vm.expectRevert(abi.encodeWithSelector(SuperpositionVault.OrderAlreadyUsed.selector, orderHash));
        e.run();

        // No double fill: the attacker EOA holds no STOLEN-MAKER (was 200 on the original code).
        assertEq(mt.balanceOf(ATTACKER), 0, "attacker holds no STOLEN-MAKER");
        assertEq(e.secondFillLoot(), 0, "no replay fill");
        assertEq(e.attackerLoot(), 0, "nothing forwarded");
    }

    /// The attack's steps one by one on the patched vault: the authorized fill goes
    /// through, the maker's balance recovers, and the replay of the same signed order is
    /// rejected. The taker keeps exactly the 100 the signature authorized; the maker keeps
    /// the recovered 100.
    function test_patched_replayAfterBalanceRecoveryRejected() public {
        _deployMarket();
        makerToken.mint(address(maker), FILL);
        Order memory order = _order(type(uint256).max);
        bytes32 orderHash = hashOrder(order);
        maker.signOrder(orderHash);

        vault.swap(order, "");
        assertTrue(vault.usedOrders(orderHash), "order consumed");
        assertEq(makerToken.balanceOf(address(this)), FILL, "authorized fill");

        makerToken.mint(address(maker), FILL); // balance recovers: 100 >= nonceBalance 100
        vm.expectRevert(abi.encodeWithSelector(SuperpositionVault.OrderAlreadyUsed.selector, orderHash));
        vault.swap(order, "");

        assertEq(makerToken.balanceOf(address(this)), FILL, "still a single fill");
        assertEq(makerToken.balanceOf(address(maker)), FILL, "maker keeps the recovered 100");
        assertEq(takerToken.balanceOf(address(maker)), PRICE, "maker paid once");
    }

    /// Honest use still works: a signed order fills and settles both legs, and a second,
    /// separately signed order from the same maker fills too.
    function test_patched_honestFillsStillWork() public {
        _deployMarket();
        makerToken.mint(address(maker), 2 * FILL);

        Order memory o1 = _order(block.timestamp + 1 days);
        Order memory o2 = _order(block.timestamp + 2 days); // a new order, a new hash
        maker.signOrder(hashOrder(o1));
        maker.signOrder(hashOrder(o2));

        vault.swap(o1, "");
        assertEq(makerToken.balanceOf(address(this)), FILL, "first order filled");
        assertEq(takerToken.balanceOf(address(maker)), PRICE, "maker paid for the first");

        vault.swap(o2, "");
        assertEq(makerToken.balanceOf(address(this)), 2 * FILL, "second order filled");
        assertEq(takerToken.balanceOf(address(maker)), 2 * PRICE, "maker paid for both");
        assertEq(makerToken.balanceOf(address(maker)), 0, "maker sold its 200");
        assertTrue(vault.usedOrders(hashOrder(o1)) && vault.usedOrders(hashOrder(o2)), "both consumed");

        // An unsigned order is still rejected.
        Order memory o3 = _order(block.timestamp + 3 days);
        vm.expectRevert(SuperpositionVault.InvalidSignature.selector);
        vault.swap(o3, "");
    }
}
