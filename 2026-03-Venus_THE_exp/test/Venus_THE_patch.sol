// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {VenusVtheBorrowBehalfRuntime} from "./Venus_THE_exp.sol";

// Patch verification for the Venus vTHE donation attack (BSC, March 2026).
//
// The fix (patch/fix.diff) is Venus's own: VenusProtocol/venus-protocol PR #664
// ("[VPD-808] Add internal cash to prevent donation attack"). getCashPrior() returns a
// stored `internalCash` that only doTransferIn / doTransferOut move, instead of the
// vToken's raw underlying balanceOf(). The patched runtime in patch/runtime/<address>.hex
// is the patched source (patch/src/...) compiled with the on-chain VBep20Delegate's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode.
//
// Every core-pool vToken the attack touches (vTHE, vUSDC, vCAKE, vWBNB) delegates to the
// same implementation, so etching it patches all four. The new `internalCash` slot starts
// at 0 after an upgrade; Venus initialises it with the admin call sweepTokenAndSync(0)
// (internalCash = balanceOf(vToken)). _applyPatch() does exactly that, as the vToken admin,
// before the attack. The Playground models the same post-migration state with
// storageOverrides (slot 0x1a = the balance at the fork block); test_patched_migrationState
// checks that those values are what the admin call writes.
//
// Run offline: _shared/run_poc.sh 2026-03-Venus_THE_exp -vv

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IVTokenP {
    function admin() external view returns (address);
    function underlying() external view returns (address);
    function mint(uint256) external returns (uint256);
    function borrow(uint256) external returns (uint256);
    function repayBorrow(uint256) external returns (uint256);
    function redeem(uint256) external returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function borrowBalanceStored(address) external view returns (uint256);
    function borrowBalanceCurrent(address) external returns (uint256);
    function exchangeRateStored() external view returns (uint256);
    function getCash() external view returns (uint256);
    function internalCash() external view returns (uint256);
    function sweepTokenAndSync(uint256) external;
}

interface IComptrollerP {
    function enterMarkets(address[] calldata) external returns (uint256[] memory);
}

interface IAttack {
    function attack() external;
}

contract VenusTHEPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x1be1ce8352328278ac4e0488436c0f1607282550.hex";
    address constant IMPL = 0x1be1CE8352328278Ac4e0488436c0f1607282550; // VBep20Delegate
    uint256 constant FORK_BLOCK = 86_731_940;
    bytes32 constant INTERNAL_CASH_SLOT = bytes32(uint256(0x1a)); // VTokenStorage slot 26 (first __gap slot)

    address constant ATTACKER_EOA = 0x43C743e316F40d4511762EEdf6f6D484F67b2F82;
    address constant ATTACK_CONTRACT = 0x737bc98F1D34E19539C074B8Ad1169d5d45dA619;
    address constant VICTIM = 0x1A35bD28EFD46CfC46c2136f878777D69ae16231;

    IComptrollerP constant COMPTROLLER = IComptrollerP(0xfD36E2c2a6789Db23113685031d7F16329158384);
    IERC20P constant USDC = IERC20P(0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d);
    IERC20P constant THE = IERC20P(0xF4C8E32EaDEC4BFe97E0F595AdD0f4450a863a11);
    IERC20P constant CAKE = IERC20P(0x0E09FaBB73Bd3Ade0a17ECC321fD13a19e81cE82);
    IERC20P constant WBNB = IERC20P(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IVTokenP constant VTHE = IVTokenP(0x86e06EAfa6A1eA631Eab51DE500E3D474933739f);
    IVTokenP constant VUSDC = IVTokenP(0xecA88125a5ADbe82614ffC12D0DB554E2e2867C8);
    IVTokenP constant VCAKE = IVTokenP(0x86aC3974e2BD0d60825230fa6F355fF11409df5c);
    IVTokenP constant VWBNB = IVTokenP(0x6bCa74586218dB34cdB402295796b79663d816e9);

    uint256 constant CAKE_BORROW_AMOUNT = 913_858_263_360_521_396_654_198;
    uint256 constant WBNB_BORROW_AMOUNT = 1_972_530_910_582_753_621_682;
    uint256 constant THE_DONATION_TOTAL = 36_096_716_105_623_166_306_174_220;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(IMPL, "VBep20Delegate");
        vm.label(address(VTHE), "vTHE");
        vm.label(address(VUSDC), "vUSDC");
        vm.label(address(VCAKE), "vCAKE");
        vm.label(address(VWBNB), "vWBNB");
    }

    function _markets() internal pure returns (IVTokenP[4] memory m) {
        m = [VTHE, VUSDC, VCAKE, VWBNB];
    }

    /// Etch the builder's patched runtime and run Venus's post-upgrade migration
    /// (admin sweepTokenAndSync(0) on each market: internalCash = underlying balance).
    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        IVTokenP[4] memory m = _markets();
        for (uint256 i; i < 4; i++) {
            vm.prank(m[i].admin());
            m[i].sweepTokenAndSync(0);
        }
    }

    function _attack() internal {
        // CREATE2: the fork state already has code at this test contract's first CREATE address
        VenusVtheBorrowBehalfRuntime template = new VenusVtheBorrowBehalfRuntime{salt: bytes32(uint256(1))}();
        vm.etch(ATTACK_CONTRACT, address(template).code);
        vm.prank(ATTACKER_EOA);
        IAttack(ATTACK_CONTRACT).attack();
    }

    /// Control: on the original code the donation inflates vTHE and the victim's account is drained.
    function test_vulnerable_exploitBorrowsOntoVictim() public {
        uint256 rateBefore = VTHE.exchangeRateStored();
        _attack();
        emit log_named_decimal_uint("vulnerable: attacker CAKE", CAKE.balanceOf(ATTACK_CONTRACT), 18);
        emit log_named_decimal_uint("vulnerable: attacker WBNB", WBNB.balanceOf(ATTACK_CONTRACT), 18);
        emit log_named_uint("vulnerable: vTHE exchangeRate before", rateBefore);
        emit log_named_uint("vulnerable: vTHE exchangeRate after ", VTHE.exchangeRateStored());
        assertEq(CAKE.balanceOf(ATTACK_CONTRACT), CAKE_BORROW_AMOUNT, "CAKE stolen");
        assertEq(WBNB.balanceOf(ATTACK_CONTRACT), WBNB_BORROW_AMOUNT, "WBNB stolen");
        assertGt(VTHE.exchangeRateStored(), rateBefore * 3, "donation inflated the exchange rate (3.8x)");
    }

    /// The patched code: the same attack reverts and nothing is borrowed onto the victim.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 usdcDebt = VUSDC.borrowBalanceStored(VICTIM);
        uint256 cakeDebt = VCAKE.borrowBalanceStored(VICTIM);
        uint256 wbnbDebt = VWBNB.borrowBalanceStored(VICTIM);
        uint256 vTheThe = THE.balanceOf(address(VTHE));
        uint256 vCakeCake = CAKE.balanceOf(address(VCAKE));
        uint256 vWbnbWbnb = WBNB.balanceOf(address(VWBNB));

        // CREATE2: the fork state already has code at this test contract's first CREATE address
        VenusVtheBorrowBehalfRuntime template = new VenusVtheBorrowBehalfRuntime{salt: bytes32(uint256(1))}();
        vm.etch(ATTACK_CONTRACT, address(template).code);
        vm.prank(ATTACKER_EOA);
        // borrowAllowed returns INSUFFICIENT_LIQUIDITY; borrowFresh reverts with "math error"
        vm.expectRevert(bytes("math error"));
        IAttack(ATTACK_CONTRACT).attack();

        emit log_named_decimal_uint("patched: attacker CAKE", CAKE.balanceOf(ATTACK_CONTRACT), 18);
        emit log_named_decimal_uint("patched: attacker WBNB", WBNB.balanceOf(ATTACK_CONTRACT), 18);
        assertEq(CAKE.balanceOf(ATTACK_CONTRACT), 0, "no CAKE stolen");
        assertEq(WBNB.balanceOf(ATTACK_CONTRACT), 0, "no WBNB stolen");
        assertEq(VUSDC.borrowBalanceStored(VICTIM), usdcDebt, "victim USDC debt unchanged");
        assertEq(VCAKE.borrowBalanceStored(VICTIM), cakeDebt, "victim CAKE debt unchanged");
        assertEq(VWBNB.borrowBalanceStored(VICTIM), wbnbDebt, "victim WBNB debt unchanged");
        assertEq(THE.balanceOf(address(VTHE)), vTheThe, "donors' THE not moved");
        assertEq(CAKE.balanceOf(address(VCAKE)), vCakeCake, "vCAKE cash intact");
        assertEq(WBNB.balanceOf(address(VWBNB)), vWbnbWbnb, "vWBNB cash intact");
    }

    /// The root cause is gone: a direct THE transfer into vTHE no longer moves its exchange rate.
    function test_patched_donationDoesNotMoveExchangeRate() public {
        _applyPatch();
        uint256 rateBefore = VTHE.exchangeRateStored();
        uint256 cashBefore = VTHE.getCash();
        // the attack's donation leg, on its own
        deal(address(THE), address(this), THE_DONATION_TOTAL);
        THE.transfer(address(VTHE), THE_DONATION_TOTAL);
        emit log_named_uint("patched: vTHE exchangeRate before donation", rateBefore);
        emit log_named_uint("patched: vTHE exchangeRate after donation ", VTHE.exchangeRateStored());
        assertEq(VTHE.exchangeRateStored(), rateBefore, "exchange rate unchanged by donation");
        assertEq(VTHE.getCash(), cashBefore, "getCash ignores the donation");
        assertEq(THE.balanceOf(address(VTHE)), cashBefore + THE_DONATION_TOTAL, "tokens did arrive");
    }

    /// Honest users still supply and borrow through the patched vToken, at the fair exchange
    /// rate, and internalCash follows every transfer. Only vUSDC mint/borrow are exercised:
    /// the sparse fork dump holds just the state the attack touched, so other paths (repay,
    /// redeem, vTHE mint) hit uncaptured Comptroller state (facet selectors, supply caps)
    /// and revert on the original code too.
    function test_patched_supplyAndBorrowStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 supplyAmt = 10_000e18;
        uint256 borrowAmt = 2_000e18;
        uint256 cash0 = VUSDC.internalCash();

        // alice: supply USDC as collateral and borrow USDC against it
        deal(address(USDC), alice, supplyAmt);
        vm.startPrank(alice);
        USDC.approve(address(VUSDC), supplyAmt);
        assertEq(VUSDC.mint(supplyAmt), 0, "mint ok");
        assertEq(VUSDC.internalCash(), cash0 + supplyAmt, "mint adds to internalCash");
        address[] memory mkts = new address[](1);
        mkts[0] = address(VUSDC);
        COMPTROLLER.enterMarkets(mkts);
        assertEq(VUSDC.borrow(borrowAmt), 0, "borrow ok");
        vm.stopPrank();
        assertEq(USDC.balanceOf(alice), borrowAmt, "borrowed USDC received");
        assertEq(VUSDC.borrowBalanceStored(alice), borrowAmt, "debt recorded");
        assertEq(VUSDC.internalCash(), cash0 + supplyAmt - borrowAmt, "borrow takes from internalCash");

        // bob: a second USDC supplier is minted vUSDC at the fair exchange rate
        uint256 cash1 = VUSDC.internalCash();
        deal(address(USDC), bob, supplyAmt);
        vm.startPrank(bob);
        USDC.approve(address(VUSDC), supplyAmt);
        assertEq(VUSDC.mint(supplyAmt), 0, "bob mint ok");
        vm.stopPrank();
        uint256 rate = VUSDC.exchangeRateStored();
        emit log_named_decimal_uint("patched: bob vUSDC minted for 10,000 USDC", VUSDC.balanceOf(bob), 8);
        assertApproxEqRel(VUSDC.balanceOf(bob) * rate / 1e18, supplyAmt, 1e12, "vUSDC worth what bob deposited");
        assertEq(VUSDC.internalCash(), cash1 + supplyAmt, "internalCash grew by bob's deposit");

        assertEq(VUSDC.getCash(), VUSDC.internalCash(), "getCash reports internalCash");
        assertEq(VUSDC.internalCash(), USDC.balanceOf(address(VUSDC)), "no donations: internalCash = real balance");
    }

    /// The Playground's storageOverrides (slot 0x1a) equal what the migration call writes.
    function test_patched_migrationState() public {
        _applyPatch();
        uint256[4] memory overlay = [
            uint256(0x93e481fca39040125b13e),
            uint256(0x11b1f6883f4bc11d7e956c),
            uint256(0xcde5eebd9875f7ec3efcd),
            uint256(0x10a7c34705d6593b1b06)
        ];
        IVTokenP[4] memory m = _markets();
        for (uint256 i; i < 4; i++) {
            assertEq(uint256(vm.load(address(m[i]), INTERNAL_CASH_SLOT)), overlay[i], "overlay value = synced cash");
            assertEq(m[i].internalCash(), IERC20P(m[i].underlying()).balanceOf(address(m[i])), "synced to balance");
        }
    }
}
