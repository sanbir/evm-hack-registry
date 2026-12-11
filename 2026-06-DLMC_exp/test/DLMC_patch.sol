// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

// The PoC's own attack contracts (DLMCExploit, DLMCBuyHelper) and constants, reused unchanged.
import "./DLMC_exp.sol";

// Patch verification for the DLMC exploit (BSC, June 2026).
//
// The fix (patch/fix.diff): DLMCToken._updatePrice() no longer subtracts the contract's own
// LPT balance from `circulatingSupply`. That balance already contains PRE_MINED_LP (subtracted
// just above) plus the LPT buy() parks for buyers, so the second subtraction made the
// denominator collapse once outside holdings passed PRE_MINED_LP. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/contracts/DLMCToken.sol)
// compiled with the on-chain contract's exact compiler settings, immutables carried over; it
// is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-DLMC_exp --match-path test/DLMC_patch.sol -vv

/// The PoC's attack without the flash swap: the same two buys and the same sell sizing,
/// paid for with the attacker's own USDT, so the outcome can be measured instead of reverting.
contract SelfFundedDLMCAttack {
    IDLMCToken private constant dlmc = IDLMCToken(DLMC_TOKEN);
    IERC20 private constant usdt = IERC20(USDT_TOKEN);

    function run() external returns (uint256 sold, uint256 usdtBack) {
        dlmc.registerAffiliate(REGISTERED_REFERRER);
        usdt.approve(DLMC_TOKEN, type(uint256).max);
        dlmc.buy(420_000 ether);

        DLMCBuyHelper helper = new DLMCBuyHelper();
        usdt.transfer(address(helper), 1_000_000 ether);
        helper.buy(DLMC_TOKEN, USDT_TOKEN, address(this), 1_000_000 ether);

        uint256 tokenBalance = dlmc.balanceOf(address(this));
        uint256 liquidityBacked = (usdt.balanceOf(DLMC_TOKEN) * 1e18) / dlmc.livePrice();
        sold = tokenBalance < liquidityBacked ? tokenBalance : liquidityBacked;
        dlmc.sell(sold);
        usdtBack = usdt.balanceOf(address(this));
    }
}

contract DLMCPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xf2ca2a3572b26ae7c479dc7ae36d922113b1bdf2.hex";
    bytes32 constant SALT = keccak256("DLMC_patch");

    IDLMCToken constant dlmc = IDLMCToken(DLMC_TOKEN);
    IERC20 constant usdt = IERC20(USDT_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 106_091_606);
        vm.label(DLMC_TOKEN, "DLMCToken");
        vm.label(USDT_TOKEN, "USDT");
        vm.label(PANCAKE_USDT_WBNB_PAIR, "Pancake USDT/WBNB pair");
        vm.label(REGISTERED_REFERRER, "Registered DLMC referrer");
    }

    function _applyPatch() internal {
        vm.etch(DLMC_TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The fork state already holds code at this test contract's first CREATE address, so the
    // PoC's exploit is deployed with CREATE2 (same bytecode, same constructor argument).
    function _deployExploit() internal returns (DLMCExploit exploit) {
        exploit = new DLMCExploit{salt: SALT}(ATTACKER);
    }

    function _execute(DLMCExploit exploit) internal {
        vm.prank(ATTACK_DEPLOYER, ATTACK_DEPLOYER);
        exploit.execute();
    }

    /// Control: on the original code the attack drains DLMCToken's USDT backing.
    function test_vulnerable_exploitDrainsUsdtBacking() public {
        uint256 dlmcBefore = usdt.balanceOf(DLMC_TOKEN);
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);
        _execute(_deployExploit());
        uint256 profit = usdt.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: DLMCToken USDT before", dlmcBefore, 18);
        emit log_named_decimal_uint("vulnerable: DLMCToken USDT after", usdt.balanceOf(DLMC_TOKEN), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        assertGt(profit, 222_000 ether, "vulnerable DLMCToken should be drained");
        assertLe(usdt.balanceOf(DLMC_TOKEN), 10, "USDT backing drained");
    }

    /// The patched contract: the same flash-swap attack cannot repay the loan, so the whole
    /// transaction reverts and DLMCToken keeps every USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 dlmcBefore = usdt.balanceOf(DLMC_TOKEN);
        uint256 attackerBefore = usdt.balanceOf(ATTACKER);
        uint256 priceBefore = dlmc.livePrice();
        DLMCExploit exploit = _deployExploit();

        vm.prank(ATTACK_DEPLOYER, ATTACK_DEPLOYER);
        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        exploit.execute();

        emit log_named_decimal_uint("patched: DLMCToken USDT after", usdt.balanceOf(DLMC_TOKEN), 18);
        assertEq(usdt.balanceOf(DLMC_TOKEN), dlmcBefore, "DLMCToken keeps its USDT");
        assertEq(usdt.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(dlmc.livePrice(), priceBefore, "price untouched");
    }

    /// Without the flash swap (the attacker's own 1,420,000 USDT), the same buys and sell now
    /// lose money: the price moves only a little, so the sell returns a fraction of the deposit
    /// and the pre-existing backing stays in DLMCToken.
    function test_patched_selfFundedAttackLoses() public {
        _applyPatch();
        uint256 dlmcBefore = usdt.balanceOf(DLMC_TOKEN);
        SelfFundedDLMCAttack attacker = new SelfFundedDLMCAttack();
        deal(USDT_TOKEN, address(attacker), 1_420_000 ether);
        (uint256 sold, uint256 usdtBack) = attacker.run();
        emit log_named_decimal_uint("patched: livePrice after both buys and the sell", dlmc.livePrice(), 18);
        emit log_named_decimal_uint("patched: LPT sold", sold, 18);
        emit log_named_decimal_uint("patched: USDT back out of 1,420,000 deposited", usdtBack, 18);
        emit log_named_decimal_uint("patched: DLMCToken USDT after", usdt.balanceOf(DLMC_TOKEN), 18);
        assertLt(usdtBack, 1_420_000 ether, "the attacker gets back less than it deposited");
        assertGe(usdt.balanceOf(DLMC_TOKEN), dlmcBefore, "pre-existing backing stays");
    }

    /// The patched token still trades: a buy moves the price by at most the 15% skim, a
    /// referral bonus is paid in LPT, and that LPT sells back for USDT at livePrice.
    function test_patched_buyReferralAndSellStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(USDT_TOKEN, alice, 20_000 ether);
        deal(USDT_TOKEN, bob, 1_000_000 ether);

        vm.startPrank(alice);
        dlmc.registerAffiliate(REGISTERED_REFERRER);
        usdt.approve(DLMC_TOKEN, type(uint256).max);
        dlmc.buy(20_000 ether);
        vm.stopPrank();

        // A 1,000,000 USDT buy (the deposit that moved the price 54x before the fix).
        uint256 priceBefore = dlmc.livePrice();
        vm.startPrank(bob);
        dlmc.registerAffiliate(alice);
        usdt.approve(DLMC_TOKEN, type(uint256).max);
        dlmc.buy(1_000_000 ether);
        vm.stopPrank();
        uint256 priceAfter = dlmc.livePrice();
        emit log_named_decimal_uint("patched: livePrice before 1M buy", priceBefore, 18);
        emit log_named_decimal_uint("patched: livePrice after 1M buy", priceAfter, 18);
        assertGt(priceAfter, priceBefore, "a buy still raises the price");
        assertLt(priceAfter, (priceBefore * 120) / 100, "but by less than 20%");

        // Alice holds her referral bonus and can sell it at livePrice.
        uint256 bonus = dlmc.balanceOf(alice);
        assertGt(bonus, 0, "referral bonus paid in LPT");
        uint256 expected = (bonus * priceAfter) / 1e18;
        uint256 aliceUsdtBefore = usdt.balanceOf(alice);
        vm.prank(alice);
        dlmc.sell(bonus);
        emit log_named_decimal_uint("patched: alice bonus LPT sold", bonus, 18);
        emit log_named_decimal_uint("patched: alice USDT received", usdt.balanceOf(alice) - aliceUsdtBefore, 18);
        assertEq(usdt.balanceOf(alice) - aliceUsdtBefore, expected, "sell pays amount * livePrice");
        assertEq(dlmc.balanceOf(alice), 0, "LPT burned");
    }
}
