// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the Yodl Router exploit (Ethereum, Aug 2024).
//
// The fix (patch/fix.diff): AbstractYodlRouter.transferFee() changes from `public` to
// `internal`, the change Yodl made in its router repository (commit 898cdfb). The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with
// the on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-08-YodlRouter_exp --match-path test/YodlRouter_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IYodlRouter {
    struct YApp {
        address yApp;
        uint256 sessionId;
        bytes[] payload;
    }

    struct YodlTransferParams {
        bytes32 memo;
        uint256 amount;
        address[2] priceFeeds;
        address token;
        address receiver;
        address extraFeeReceiver;
        uint256 extraFeeBps;
        uint256 yd;
        YApp[] yAppList;
    }

    function transferFee(uint256 amount, uint256 feeBps, address token, address from, address to)
        external
        returns (uint256);
    function yodlWithToken(YodlTransferParams calldata params) external payable returns (uint256);
    function calculateFee(uint256 amount, uint256 feeBps) external pure returns (uint256);
}

contract YodlRouterPatchTest is Test {
    IYodlRouter constant ROUTER = IYodlRouter(payable(0xE3A0bc3483AE5a04DB7eF2954315133a6F7D228E));
    IERC20Min constant USDC = IERC20Min(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    string constant PATCHED_RUNTIME = "patch/runtime/0xe3a0bc3483ae5a04db7ef2954315133a6f7d228e.hex";
    uint256 constant FEE_BPS = 10_000; // the attacker's 100% "fee"
    uint256 constant TOTAL_DRAINED = 47_809_355_551; // 47,809.355551 USDC

    address constant ATTACKER = 0xeDee6379fE90bD9B85d8d0B767d4a6deB0DC9dcF;

    address[4] victims = [
        0x5322BFF39339eDa261Bf878Fa7d92791Cc969Bb0,
        0xa7b7d4ebF1F5035F3b289139baDa62f981f2916E,
        0x2c349022df145C1a2eD895B5577905e6F1Bc7881,
        0x96D0F726FD900E199680277aAaD326fbdebc6BF9
    ];
    uint256[4] amounts = [uint256(45_588_747_326), 1_219_608_225, 1_000_000_000, 1_000_000];

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20_520_368);
        vm.label(address(ROUTER), "YodlRouter");
        vm.label(address(USDC), "USDC");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(ROUTER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _victimBalances() internal view returns (uint256[4] memory b) {
        for (uint256 i; i < 4; ++i) b[i] = USDC.balanceOf(victims[i]);
    }

    /// Control: on the original router the same four calls move 47,809.355551 USDC to the attacker.
    function test_vulnerable_exploitDrainsAllowances() public {
        uint256[4] memory before = _victimBalances();
        vm.startPrank(ATTACKER);
        for (uint256 i; i < 4; ++i) {
            ROUTER.transferFee(amounts[i], FEE_BPS, address(USDC), victims[i], ATTACKER);
        }
        vm.stopPrank();
        uint256[4] memory afterB = _victimBalances();
        for (uint256 i; i < 4; ++i) assertEq(before[i] - afterB[i], amounts[i], "victim drained");
        emit log_named_decimal_uint("vulnerable: attacker USDC", USDC.balanceOf(ATTACKER), 6);
        assertEq(USDC.balanceOf(ATTACKER), TOTAL_DRAINED, "attacker gets 47,809.355551 USDC");
    }

    /// Patched: every one of the attacker's calls reverts (no external transferFee any more);
    /// victims keep their USDC and their allowances, the attacker gets nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[4] memory before = _victimBalances();
        uint256[4] memory allowBefore;
        for (uint256 i; i < 4; ++i) allowBefore[i] = USDC.allowance(victims[i], address(ROUTER));
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);

        vm.startPrank(ATTACKER);
        for (uint256 i; i < 4; ++i) {
            // The selector matches no function and the router has no fallback: empty revert data.
            vm.expectRevert(bytes(""));
            ROUTER.transferFee(amounts[i], FEE_BPS, address(USDC), victims[i], ATTACKER);
        }
        vm.stopPrank();

        uint256[4] memory afterB = _victimBalances();
        for (uint256 i; i < 4; ++i) {
            assertEq(afterB[i], before[i], "victim balance unchanged");
            assertEq(USDC.allowance(victims[i], address(ROUTER)), allowBefore[i], "allowance unchanged");
        }
        emit log_named_decimal_uint("patched: victim 1 USDC kept", afterB[0], 6);
        emit log_named_decimal_uint("patched: attacker USDC", USDC.balanceOf(ATTACKER), 6);
        assertEq(USDC.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(attackerBefore, 0);
    }

    /// The patch keeps payments working: yodlWithToken() still charges the extra fee through the
    /// (now internal) transferFee(), taking it from the payer only.
    function test_patched_paymentWithExtraFeeStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address carol = makeAddr("carol"); // third-party extra-fee receiver
        uint256 amount = 100e6; // 100 USDC

        // Fund alice from a USDC holder (victim 1 at the fork block).
        vm.prank(victims[0]);
        USDC.transfer(alice, amount);

        vm.startPrank(alice);
        USDC.approve(address(ROUTER), amount);
        IYodlRouter.YodlTransferParams memory p;
        p.amount = amount;
        p.token = address(USDC);
        p.receiver = bob;
        p.extraFeeReceiver = carol;
        p.extraFeeBps = 50; // 0.5%
        uint256 received = ROUTER.yodlWithToken(p);
        vm.stopPrank();

        assertEq(USDC.balanceOf(carol), 0.5e6, "carol gets the 0.5% extra fee");
        assertEq(received, 99.5e6, "router reports 99.5 USDC received");
        assertEq(USDC.balanceOf(bob), 99.5e6, "bob receives the rest");
        assertEq(USDC.balanceOf(alice), 0, "alice paid exactly 100 USDC");
        assertEq(ROUTER.calculateFee(amount, 50), 0.5e6, "public calculateFee still available");
    }
}
