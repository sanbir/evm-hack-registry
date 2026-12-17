// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
// The Playground's copy of the attack (same calls as test/WiseLending_exp.sol, without
// the forge-std Test base): `ContractTest.testExploit()` runs the whole exploit.
import {ContractTest as WiseExploit} from "./2023-10-WiseLending.sol";

// Patch verification for the Wise Lending (Oct 2023) share-rounding exploit.
//
// The fix (patch/fix.diff): exact-amount withdrawals burn
// ceil(amount * totalDepositShares / pseudoTotalPool) lending shares instead of the
// truncated value, so a withdrawal that moves tokens always burns at least one share.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/...) compiled with the on-chain contract's exact compiler
// settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-10-WiseLending_exp --match-path test/WiseLending_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface IPositionNFTsMin {
    function mintPositionForUser(address _user) external returns (uint256);
}

interface IWiseLendingMin {
    function getTotalDepositShares(address _poolToken) external view returns (uint256);
    function getPseudoTotalPool(address _poolToken) external view returns (uint256);
    function getPositionLendingShares(uint256 _nftId, address _poolToken) external view returns (uint256);
    function calculateLendingShares(address _poolToken, uint256 _amount) external view returns (uint256);
    function depositExactAmount(uint256 _nftId, address _poolToken, uint256 _amount) external returns (uint256);
    function withdrawExactAmount(uint256 _nftId, address _poolToken, uint256 _amount) external returns (uint256);
    function withdrawExactShares(uint256 _nftId, address _poolToken, uint256 _shares) external returns (uint256);
    function syncManually(address _poolToken) external;
}

contract WiseLendingPatchTest is Test {
    address constant WISE = 0x84524bAa1951247b3A2617A843e6eCe915Bb9674;
    IWiseLendingMin constant WISE_LENDING = IWiseLendingMin(WISE);
    IPositionNFTsMin constant POSITION_NFTS = IPositionNFTsMin(0x9D6d4e2AfAB382ae9B52807a4B36A8d2Afc78b07);
    IERC20Min constant WBTC = IERC20Min(0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599);
    IERC20Min constant AETHWETH = IERC20Min(0x4d5F47FA6A74757f35C14fD3a6Ef8E3C9BC514E8);
    IERC20Min constant AETHUSDT = IERC20Min(0x23878914EFE38d27C4D67Ab83ed1b93A74D4086a);
    IERC20Min constant SDAI = IERC20Min(0x83F20F44975D03b1b09e64809B757c47f942BEeA);

    string constant PATCHED_RUNTIME = "patch/runtime/0x84524baa1951247b3a2617a843e6ece915bb9674.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_342_120);
        vm.label(WISE, "WiseLending");
        vm.label(address(WBTC), "WBTC");
    }

    /// The fork state already has code at this test's first CREATE address, so the
    /// exploit contract is deployed with CREATE2 and a fixed salt.
    function _deployExploit() internal returns (WiseExploit) {
        return new WiseExploit{salt: bytes32(uint256(0x5715))}();
    }

    function _applyPatch() internal {
        vm.etch(WISE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the original code lets the attack drain the pools (same exploit contract,
    /// same fork block).
    function test_vulnerable_exploitDrainsPools() public {
        uint256 wiseAEthWETH = AETHWETH.balanceOf(WISE);
        WiseExploit exploit = _deployExploit();
        exploit.testExploit();

        emit log_named_decimal_uint("vulnerable: attacker aEthWETH", AETHWETH.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("vulnerable: attacker aEthUSDT", AETHUSDT.balanceOf(address(exploit)), 6);
        emit log_named_decimal_uint("vulnerable: attacker sDAI", SDAI.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("vulnerable: WiseLending aEthWETH before", wiseAEthWETH, 18);
        emit log_named_decimal_uint("vulnerable: WiseLending aEthWETH after", AETHWETH.balanceOf(WISE), 18);
        assertEq(AETHWETH.balanceOf(address(exploit)), 98_969_695_913_405_122_899, "aEthWETH drained");
        assertEq(SDAI.balanceOf(address(exploit)), 16_161_480_100_000_000_000_000, "sDAI drained");
    }

    /// The patched contract: the same attack reverts; nothing leaves WiseLending.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 wiseAEthWETH = AETHWETH.balanceOf(WISE);
        uint256 wiseSDAI = SDAI.balanceOf(WISE);
        uint256 wiseWBTC = WBTC.balanceOf(WISE);
        WiseExploit exploit = _deployExploit();

        vm.expectRevert(stdError.arithmeticError);
        exploit.testExploit();

        emit log_named_decimal_uint("patched: attacker aEthWETH", AETHWETH.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: WiseLending aEthWETH after", AETHWETH.balanceOf(WISE), 18);
        assertEq(AETHWETH.balanceOf(address(exploit)), 0, "no aEthWETH borrowed");
        assertEq(SDAI.balanceOf(address(exploit)), 0, "no sDAI borrowed");
        assertEq(AETHWETH.balanceOf(WISE), wiseAEthWETH, "aEthWETH pool intact");
        assertEq(SDAI.balanceOf(WISE), wiseSDAI, "sDAI pool intact");
        assertEq(WBTC.balanceOf(WISE), wiseWBTC, "WBTC pool intact");
    }

    /// The exact step the exploit relied on: after a donation, a withdraw below one
    /// share's worth burned 0 shares on the original code; the patched code burns 1.
    function test_patched_smallWithdrawBurnsAShare() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(WBTC), alice, 50e8);

        vm.startPrank(alice);
        uint256 nft = POSITION_NFTS.mintPositionForUser(alice);
        WBTC.approve(WISE, type(uint256).max);
        WISE_LENDING.depositExactAmount(nft, address(WBTC), 1);
        WBTC.transfer(WISE, 50e8 - 1); // donation, absorbed by the next syncPool
        WISE_LENDING.syncManually(address(WBTC)); // syncPool -> _cleanUp folds it into pseudoTotalPool
        uint256 shares = WISE_LENDING.getTotalDepositShares(address(WBTC));
        uint256 pseudo = WISE_LENDING.getPseudoTotalPool(address(WBTC));
        uint256 amount = (pseudo - 1) / shares; // just under one share's worth
        uint256 before = WISE_LENDING.getPositionLendingShares(nft, address(WBTC));
        // what the original round-down formula would burn for this amount
        assertEq(WISE_LENDING.calculateLendingShares(address(WBTC), amount), 0, "round-down value would be 0");
        uint256 burned = WISE_LENDING.withdrawExactAmount(nft, address(WBTC), amount);
        vm.stopPrank();

        emit log_named_uint("patched: totalDepositShares", shares);
        emit log_named_uint("patched: pseudoTotalPool", pseudo);
        emit log_named_uint("patched: withdraw amount", amount);
        emit log_named_uint("patched: shares burned", burned);
        assertEq(burned, 1, "withdraw burns one share");
        assertEq(WISE_LENDING.getPositionLendingShares(nft, address(WBTC)), before - 1, "position debited");
    }

    /// Honest lending still works: deposit, partial exact-amount withdraw (shares rounded
    /// up, tokens exact), then exit by shares.
    function test_patched_depositAndWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(WBTC), alice, 1e8);
        deal(address(WBTC), bob, 2e8);

        vm.startPrank(bob);
        uint256 bobNft = POSITION_NFTS.mintPositionForUser(bob);
        WBTC.approve(WISE, type(uint256).max);
        WISE_LENDING.depositExactAmount(bobNft, address(WBTC), 2e8);
        vm.stopPrank();

        vm.startPrank(alice);
        uint256 nft = POSITION_NFTS.mintPositionForUser(alice);
        WBTC.approve(WISE, type(uint256).max);
        uint256 minted = WISE_LENDING.depositExactAmount(nft, address(WBTC), 1e8);
        assertGt(minted, 0, "deposit mints shares");
        assertEq(WISE_LENDING.getPositionLendingShares(nft, address(WBTC)), minted);

        uint256 shares = WISE_LENDING.getTotalDepositShares(address(WBTC));
        uint256 pseudo = WISE_LENDING.getPseudoTotalPool(address(WBTC));
        uint256 product = 3e7 * shares;
        uint256 expected = product % pseudo == 0 ? product / pseudo : product / pseudo + 1;
        uint256 burned = WISE_LENDING.withdrawExactAmount(nft, address(WBTC), 3e7);
        assertEq(burned, expected, "burned = ceil(amount * shares / pseudo)");
        assertEq(WBTC.balanceOf(alice), 3e7, "alice receives exactly 0.3 WBTC");

        uint256 rest = WISE_LENDING.getPositionLendingShares(nft, address(WBTC));
        WISE_LENDING.withdrawExactShares(nft, address(WBTC), rest);
        vm.stopPrank();

        emit log_named_uint("patched: alice shares minted", minted);
        emit log_named_uint("patched: shares burned for 0.3 WBTC", burned);
        emit log_named_uint("patched: alice WBTC after full exit", WBTC.balanceOf(alice));
        assertEq(WISE_LENDING.getPositionLendingShares(nft, address(WBTC)), 0, "position closed");
        assertGe(WBTC.balanceOf(alice), 1e8 - 2, "alice gets her deposit back (rounding dust)");
        assertLe(WBTC.balanceOf(alice), 1e8, "and no more");
    }
}
