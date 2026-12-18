// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the PresaleV5 slot0 price-manipulation exploit (Aug 2025).
//
// The fix (patch/fix.diff): getV3Price() reads the oracle pool's 30-minute TWAP tick with
// observe() and reverts with "Price deviates from TWAP" when the slot0 tick is more than
// 200 ticks (~2%) away from it. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/...) compiled with the on-chain implementation's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode. It is etched over the implementation the proxy
// delegates to at the fork block.
//
// Run offline: _shared/run_poc.sh 2025-08-PresaleV5_exp -vv

// The PoC's own attack contract and address constants, unchanged.
import {
    PresaleV5Attacker,
    ATTACKER,
    VULNERABLE_CONTRACT,
    PRESALE_IMPL_AT_BLOCK,
    SALE_TOKEN,
    MANIPULATED_POOL,
    IERC20Minimal,
    IPresaleV5
} from "./PresaleV5_exp.sol";

interface IOraclePool {
    function slot0()
        external
        view
        returns (
            uint160 sqrtPriceX96,
            int24 tick,
            uint16 observationIndex,
            uint16 observationCardinality,
            uint16 observationCardinalityNext,
            uint8 feeProtocol,
            bool unlocked
        );
    function increaseObservationCardinalityNext(
        uint16 observationCardinalityNext
    ) external;
}

interface IPresaleSplits {
    function wallets(
        uint256 index
    ) external view returns (address);
    function directTotalTokensSold() external view returns (uint256);
}

contract PresaleV5PatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x09c135aacd4a82b08890e930dfdc3143b4578d45.hex";
    uint256 constant FORK_BLOCK = 23_172_639;

    IERC20Minimal constant saleToken = IERC20Minimal(SALE_TOKEN);
    IPresaleV5 constant presale = IPresaleV5(VULNERABLE_CONTRACT);
    IOraclePool constant pool = IOraclePool(MANIPULATED_POOL);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(VULNERABLE_CONTRACT, "PresaleV5 proxy");
        vm.label(PRESALE_IMPL_AT_BLOCK, "PresaleV5 implementation");
        vm.label(SALE_TOKEN, "Sale token");
        vm.label(MANIPULATED_POOL, "Oracle V3 pool");
    }

    function _applyPatch() internal {
        vm.etch(PRESALE_IMPL_AT_BLOCK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as testExploit in PresaleV5_exp.sol: the attacker EOA starts with 0 ETH and the
    /// PoC's PresaleV5Attacker pays its profit to it. The fork state already has code at the plain
    /// CREATE address testExploit uses (it fails with CreateCollision), so deploy with CREATE2.
    function _deployAttacker() internal returns (PresaleV5Attacker attacker) {
        vm.deal(ATTACKER, 0);
        attacker = new PresaleV5Attacker{salt: keccak256("PresaleV5 patch test")}(ATTACKER);
    }

    function _tick() internal view returns (int24 tick) {
        (, tick,,,,,) = pool.slot0();
    }

    /// Control: on the original code the attack drains the presale's sale-token inventory
    /// and nets the attacker more than 2.3 ETH.
    function test_vulnerable_exploitDrainsPresale() public {
        uint256 presaleTokensBefore = saleToken.balanceOf(VULNERABLE_CONTRACT);
        PresaleV5Attacker attacker = _deployAttacker();

        vm.prank(ATTACKER);
        attacker.execute();

        uint256 sold = presaleTokensBefore - saleToken.balanceOf(VULNERABLE_CONTRACT);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", ATTACKER.balance, 18);
        emit log_named_decimal_uint("vulnerable: sale tokens out of the presale", sold, 18);
        assertGt(ATTACKER.balance, 2.3 ether, "vulnerable presale should pay the attacker");
        assertGt(sold, 0, "vulnerable presale should sell its inventory");
    }

    /// The patched contract at the fork block: the attack's first price quote after the dump
    /// needs a 30-minute TWAP the single-observation pool cannot give, so the transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 presaleTokensBefore = saleToken.balanceOf(VULNERABLE_CONTRACT);
        uint256 soldBefore = IPresaleSplits(VULNERABLE_CONTRACT).directTotalTokensSold();
        int24 tickBefore = _tick();
        PresaleV5Attacker attacker = _deployAttacker();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("OLD"));
        attacker.execute();

        emit log_named_decimal_uint("patched: attacker ETH", ATTACKER.balance, 18);
        emit log_named_decimal_uint("patched: presale sale tokens", saleToken.balanceOf(VULNERABLE_CONTRACT), 18);
        assertEq(ATTACKER.balance, 0, "attacker gains nothing");
        assertEq(saleToken.balanceOf(VULNERABLE_CONTRACT), presaleTokensBefore, "presale keeps its inventory");
        assertEq(IPresaleSplits(VULNERABLE_CONTRACT).directTotalTokensSold(), soldBefore, "nothing sold");
        assertEq(_tick(), tickBefore, "the dump is rolled back with the rest of the attack");
    }

    /// With a longer observation history (cardinality raised, 30 minutes passed) observe()
    /// succeeds, and the same attack is stopped by the deviation bound instead.
    function test_patched_deviationGuardWithObservationHistory() public {
        _applyPatch();
        pool.increaseObservationCardinalityNext(10);
        vm.warp(block.timestamp + 1_801);
        vm.roll(block.number + 150);

        uint256 presaleTokensBefore = saleToken.balanceOf(VULNERABLE_CONTRACT);
        PresaleV5Attacker attacker = _deployAttacker();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Price deviates from TWAP"));
        attacker.execute();

        assertEq(ATTACKER.balance, 0, "attacker gains nothing");
        assertEq(saleToken.balanceOf(VULNERABLE_CONTRACT), presaleTokensBefore, "presale keeps its inventory");
    }

    /// The patched presale still sells to an honest buyer, at exactly the old slot0 price
    /// (+ percent), once the pool has not been traded for 30 minutes.
    function test_patched_honestBuyStillWorks() public {
        _applyPatch();
        vm.warp(block.timestamp + 1_801);
        vm.roll(block.number + 150);

        uint256 amount = 1_000_000; // whole sale tokens
        (uint160 sqrtPriceX96,,,,,,) = pool.slot0();
        uint256 spotPrice = (uint256(sqrtPriceX96) / (2 ** 96)) ** 2;
        uint256 expectedEth = (amount * 1e18) / spotPrice;
        expectedEth += (expectedEth * 5) / 100; // percent = 5 at the fork block

        uint256 quote = presale.fetchPrice(amount * 1e18);
        assertEq(quote, expectedEth, "quote is the unchanged slot0 price + percent");

        address buyer = makeAddr("buyer");
        vm.deal(buyer, 1 ether);
        address wallet = IPresaleSplits(VULNERABLE_CONTRACT).wallets(0);
        uint256 walletBefore = wallet.balance;
        uint256 presaleTokensBefore = saleToken.balanceOf(VULNERABLE_CONTRACT);

        vm.prank(buyer);
        presale.buyWithEth{value: 1 ether}(amount, false);

        emit log_named_decimal_uint("honest buy: ETH paid for 1,000,000 tokens", 1 ether - buyer.balance, 18);
        assertEq(saleToken.balanceOf(buyer), amount * 1e18, "buyer receives the tokens");
        assertEq(presaleTokensBefore - saleToken.balanceOf(VULNERABLE_CONTRACT), amount * 1e18);
        assertEq(1 ether - buyer.balance, quote, "buyer pays the quote, excess refunded");
        assertEq(wallet.balance - walletBefore, quote, "split wallet receives the payment");
    }
}
