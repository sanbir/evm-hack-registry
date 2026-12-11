// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperpositionVault.swap()
// no longer measures the maker's takerToken balance before and after the callback.
// The taker must pay the vault itself; swap() checks the vault's own balance against
// this order's amount and forwards it to the maker, as Barter shipped in
// superposition-contract commit 700d532 (deployed at 0x8c649e93…a6bf). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and MaliciousTaker.
import "../patch/src/test/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar.sol";

/// An honest taker under the patched flow: in the callback it pays the vault (msg.sender)
/// exactly the amount owed. With `nested` set it fills a second order from inside the
/// first callback and pays both, which the patched vault must still settle.
contract HonestTaker is ISuperpositionCallback {
    IVault public immutable vault;
    Order internal second;
    bool internal nested;
    bool internal inside;

    constructor(IVault _vault) {
        vault = _vault;
    }

    function fill(Order calldata o) external {
        vault.swap(o, o.takerAmount, "");
    }

    function fillNested(Order calldata o1, Order calldata o2) external {
        second = o2;
        nested = true;
        vault.swap(o1, o1.takerAmount, "");
        nested = false;
    }

    function superpositionCallback(Order calldata order, uint256 actualTakerAmount, bytes calldata) external {
        require(msg.sender == address(vault), "only vault");
        if (nested && !inside) {
            inside = true;
            vault.swap(second, second.takerAmount, "");
            inside = false;
        }
        order.takerToken.transfer(msg.sender, actualTakerAmount);
    }
}

/// The attacker adapted to the patched flow: the inner (order #2) callback pays the
/// vault instead of the maker, the outer (order #1) callback still pays nothing.
contract AdaptedTaker is ISuperpositionCallback {
    IVault public immutable vault;
    Order internal order1;
    Order internal order2;
    bool internal reentered;

    constructor(IVault _vault) {
        vault = _vault;
    }

    function attack(Order calldata o1, Order calldata o2) external {
        order1 = o1;
        order2 = o2;
        vault.swap(o1, o1.takerAmount, "");
    }

    function superpositionCallback(Order calldata order, uint256 actualTakerAmount, bytes calldata) external {
        if (!reentered) {
            reentered = true;
            vault.swap(order2, order2.takerAmount, "");
        } else {
            order.takerToken.transfer(msg.sender, actualTakerAmount);
        }
    }
}

// Patch verification for finding 63500 (double order attack via the swap() callback).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63500-double-order-attack-via-callback-mechanism-mixbytes-none-bar_exp.sol.
//
// Run offline: forge test --offline -vv
contract DoubleOrderCallbackPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant AMT = 100 ether;

    MiniToken internal mk1;
    MiniToken internal mk2;
    MiniToken internal tt;
    Maker internal maker;
    SuperpositionVault internal vault;

    function _market() internal {
        mk1 = new MiniToken("Maker Token One", "STOLEN-MAKER");
        mk2 = new MiniToken("Maker Token Two", "MAKER2");
        tt = new MiniToken("Taker Token", "TAKER");
        maker = new Maker();
        vault = new SuperpositionVault();
        mk1.mint(address(maker), AMT);
        mk2.mint(address(maker), AMT);
        maker.approveToken(mk1, address(vault), type(uint256).max);
        maker.approveToken(mk2, address(vault), type(uint256).max);
    }

    function _order(MiniToken makerToken) internal view returns (Order memory) {
        return Order({
            maker: address(maker),
            makerToken: IERC20Like(address(makerToken)),
            takerToken: IERC20Like(address(tt)),
            makerAmount: AMT,
            takerAmount: AMT
        });
    }

    /// Same Exploit, same calls, patched vault: order #2's payment goes to the maker, so the
    /// vault holds 0 TAKER when it checks order #2 and the whole double fill reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken makerToken1 = e.makerToken1();
        MiniToken makerToken2 = e.makerToken2();
        MiniToken takerToken = e.takerToken();
        address m = e.makerAddr();
        address t = e.takerAddr();

        vm.expectRevert(abi.encodeWithSelector(SuperpositionVault.ReceivedLessThanMinReturn.selector, 0, AMT));
        e.run();

        assertEq(makerToken1.balanceOf(ATTACKER), 0, "attacker got no STOLEN-MAKER");
        assertEq(makerToken1.balanceOf(t), 0, "taker holds no order-1 asset");
        assertEq(makerToken1.balanceOf(m), AMT, "maker keeps order-1 asset");
        assertEq(makerToken2.balanceOf(m), AMT, "maker keeps order-2 asset");
        assertEq(takerToken.balanceOf(t), AMT, "taker keeps its 100 TAKER");
        emit log_named_decimal_uint("STOLEN-MAKER at attacker (patched)", makerToken1.balanceOf(ATTACKER), 18);
    }

    /// The attacker adapted to the new flow (inner callback pays the vault): order #2 settles
    /// and its 100 TAKER is forwarded to the maker, so order #1 finds the vault empty and reverts.
    function test_patched_adaptedAttackPayingVaultBlocked() public {
        _market();
        AdaptedTaker taker = new AdaptedTaker(vault);
        tt.mint(address(taker), AMT);

        vm.expectRevert(abi.encodeWithSelector(SuperpositionVault.ReceivedLessThanMinReturn.selector, 0, AMT));
        taker.attack(_order(mk1), _order(mk2));

        assertEq(mk1.balanceOf(address(maker)), AMT, "maker keeps order-1 asset");
        assertEq(mk2.balanceOf(address(maker)), AMT, "maker keeps order-2 asset");
        assertEq(tt.balanceOf(address(taker)), AMT, "taker keeps its 100 TAKER");
    }

    /// Honest fills still work: two separate orders, each paid to the vault in the callback,
    /// deliver 100 of each maker token to the taker and 200 TAKER to the maker.
    function test_patched_honestFillsSettle() public {
        _market();
        HonestTaker taker = new HonestTaker(vault);
        tt.mint(address(taker), 2 * AMT);

        taker.fill(_order(mk1));
        taker.fill(_order(mk2));

        assertEq(mk1.balanceOf(address(taker)), AMT, "taker received order-1 asset");
        assertEq(mk2.balanceOf(address(taker)), AMT, "taker received order-2 asset");
        assertEq(tt.balanceOf(address(maker)), 2 * AMT, "maker paid for both orders");
        assertEq(tt.balanceOf(address(vault)), 0, "vault keeps nothing");
    }

    /// A nested fill that pays for BOTH orders is still accepted: each swap() forwards the
    /// payment it holds, so the maker gets 200 TAKER for its 200 of maker tokens.
    function test_patched_nestedFillPayingBothSettles() public {
        _market();
        HonestTaker taker = new HonestTaker(vault);
        tt.mint(address(taker), 2 * AMT);

        taker.fillNested(_order(mk1), _order(mk2));

        assertEq(mk1.balanceOf(address(taker)), AMT, "taker received order-1 asset");
        assertEq(mk2.balanceOf(address(taker)), AMT, "taker received order-2 asset");
        assertEq(tt.balanceOf(address(maker)), 2 * AMT, "maker paid for both orders");
        assertEq(tt.balanceOf(address(vault)), 0, "vault keeps nothing");
    }
}
