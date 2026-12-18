// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

// The PoC's own attack contract (AttackerC) and constants, reused unchanged.
import "./AIZPTToken_exp.sol";

// Patch verification for AIZPT314 (BSC, October 2024).
//
// The fix (patch/fix.diff): sell() prices the trade on `swap_amount`, the half of the sold
// tokens that goes back into the reserve, instead of on the whole `sell_amount` (the other
// half is burned). The getAmountOut() sell quote is changed to match. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/AIZPT314.sol) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2024-10-AIZPTToken_exp --match-path test/AIZPTToken_patch.sol -vv

interface IAIZPT314 {
    function getReserves() external view returns (uint256, uint256);
    function getAmountOut(uint256 value, bool _buy) external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function totalSupply() external view returns (uint256);
}

contract AIZPTTokenPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xbe779d420b7d573c08eee226b9958737b6218888.hex";
    IAIZPT314 constant token = IAIZPT314(AIZPT);
    bytes32 constant SALT = keccak256("AIZPTToken_patch");

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 42_846_998 - 1);
        vm.label(AIZPT, "AIZPT314");
        vm.label(weth, "WBNB");
        vm.label(PancakeV3Pool, "PancakeV3 USDT/WBNB");
    }

    function _applyPatch() internal {
        vm.etch(AIZPT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack contract, same calls. The fork state already holds code at the test
    /// contract's first CREATE address (the original PoC's AttackerC, dumped after its run),
    /// so `new AttackerC()` hits CreateCollision; deploy it with CREATE2 instead.
    function _deployAttacker() internal returns (AttackerC attackerC) {
        attackerC = new AttackerC{salt: SALT}();
        vm.label(address(attackerC), "AttackerC");
    }

    /// Control: the unpatched AIZPT314 loses its BNB and the attacker keeps ~34.89 WBNB.
    function test_vulnerable_exploitDrainsBnbReserve() public {
        uint256 bnbBefore = AIZPT.balance;
        AttackerC attackerC = _deployAttacker();
        vm.prank(attacker);
        attackerC.attack();
        uint256 profit = IERC20(weth).balanceOf(attacker);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: AIZPT314 BNB before", bnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: AIZPT314 BNB after", AIZPT.balance, 18);
        assertEq(profit, 34_885_643_380_696_052_125, "vulnerable run reproduces the PoC profit");
        assertLt(AIZPT.balance, bnbBefore - 30 ether, "BNB reserve drained");
    }

    /// The patched AIZPT314: the 199 sells return less BNB than the buy cost, the flash-loan
    /// repayment fails, the whole attack reverts and the reserves are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 bnbBefore = AIZPT.balance;
        (, uint256 tokenReserveBefore) = token.getReserves();
        uint256 supplyBefore = token.totalSupply();

        AttackerC attackerC = _deployAttacker();
        vm.prank(attacker);
        vm.expectRevert(bytes("")); // WBNB.transfer: require(balanceOf[src] >= wad) with no message
        attackerC.attack();

        (, uint256 tokenReserveAfter) = token.getReserves();
        emit log_named_decimal_uint("patched: AIZPT314 BNB kept", AIZPT.balance, 18);
        emit log_named_decimal_uint("patched: attacker WBNB", IERC20(weth).balanceOf(attacker), 18);
        assertEq(AIZPT.balance, bnbBefore, "BNB reserve intact");
        assertEq(tokenReserveAfter, tokenReserveBefore, "token reserve intact");
        assertEq(token.totalSupply(), supplyBefore, "nothing burned");
        assertEq(IERC20(weth).balanceOf(attacker), 0, "attacker gains nothing");
    }

    /// Why it reverts: the same buy and 199 sells, run with the attacker's own 8000 BNB (no
    /// flash loan), return less BNB than they cost and never lower the reserve product.
    function test_patched_cornerAndDumpLosesMoney() public {
        _applyPatch();
        address whale = makeAddr("whale");
        vm.deal(whale, 8000 ether);
        (uint256 b0, uint256 r0) = token.getReserves();

        vm.startPrank(whale);
        (bool ok,) = AIZPT.call{value: 8000 ether}("");
        assertTrue(ok, "buy succeeds");
        uint256 bought = token.balanceOf(whale);
        (uint256 b1, uint256 r1) = token.getReserves();
        uint256 k = b1 * r1;
        for (uint256 i; i < 199; ++i) {
            token.transfer(AIZPT, 3_837_275 ether);
            (uint256 b, uint256 r) = token.getReserves();
            assertGe(b * r, k, "a sell never lowers the reserve product");
            k = b * r;
        }
        vm.stopPrank();

        emit log_named_decimal_uint("patched: AIZPT bought for 8000 BNB", bought, 18);
        emit log_named_decimal_uint("patched: BNB back from 199 sells", whale.balance, 18);
        emit log_named_decimal_uint("patched: AIZPT314 BNB reserve after", AIZPT.balance, 18);
        assertGe(b1 * r1, b0 * r0, "the buy does not lower the reserve product");
        assertLt(whale.balance, 8000 ether - 4.1 ether, "cannot repay the 8,004.1 WBNB flash loan");
        assertGt(AIZPT.balance, b0, "pool ends with more BNB than it started with");
    }

    /// The token still works as a self-AMM: a small buy and sell-back pay the fair constant-
    /// product amounts and getAmountOut() quotes the sell exactly.
    function test_patched_buyAndSellStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 1 ether);

        uint256 quoteBuy = token.getAmountOut(1 ether, true);
        vm.prank(alice);
        (bool ok,) = AIZPT.call{value: 1 ether}("");
        assertTrue(ok, "buy succeeds");
        uint256 got = token.balanceOf(alice);
        assertEq(got, quoteBuy, "buy pays what getAmountOut quotes");

        (uint256 b, uint256 r) = token.getReserves();
        uint256 half = got * 50 / 100;
        uint256 expectedEth = half * b / (r + half);
        assertEq(token.getAmountOut(got, false), expectedEth, "sell quote matches sell()");

        uint256 supplyBefore = token.totalSupply();
        vm.prank(alice);
        token.transfer(AIZPT, got);
        emit log_named_decimal_uint("patched: alice bought AIZPT", got, 18);
        emit log_named_decimal_uint("patched: alice BNB back", alice.balance, 18);
        assertEq(alice.balance, expectedEth, "sell pays the constant-product amount on the reserve half");
        assertGt(alice.balance, 0, "seller is paid");
        assertLt(alice.balance, 1 ether, "round trip pays the buy and sell fees");
        assertEq(token.balanceOf(alice), 0, "all tokens sold");
        assertEq(supplyBefore - token.totalSupply(), got - half, "the other half is burned");
    }
}
