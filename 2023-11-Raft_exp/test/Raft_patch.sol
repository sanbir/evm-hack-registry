// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {RaftExploit} from "./2023-11-Raft.sol";

// Patch verification for the Raft Finance exploit (Nov 2023).
//
// The fix (patch/fix.diff): ERC20Indexable.mint() converts the deposited amount to raw
// shares with divDown instead of divUp, so a deposit worth less than one share at the
// current index mints nothing. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/...) compiled with the on-chain contract's exact compiler
// settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's cheatcode-free copy of the DeFiHackLabs test
// (test/2023-11-Raft.sol, RaftExploit); the three seeds it needs (1.5 cbETH, 3,405 R and a
// 3,100 rcbETH-d debt position minted by the PositionManager) are applied here exactly as
// in the original test.
//
// Run: _shared/run_poc.sh 2023-11-Raft_exp --match-path test/Raft_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IIndexable is IERC20Like {
    function currentIndex() external view returns (uint256);
    function mint(address to, uint256 amount) external;
}

interface IPositionManager {
    struct ERC20PermitSignature {
        address token;
        uint256 value;
        uint256 deadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    function managePosition(
        address collateralToken,
        address position,
        uint256 collateralChange,
        bool isCollateralIncrease,
        uint256 debtChange,
        bool isDebtIncrease,
        uint256 maxFeePercentage,
        ERC20PermitSignature calldata permitSignature
    ) external returns (uint256, uint256);
}

contract RaftPatchTest is Test {
    IERC20Like constant cbETH = IERC20Like(0xBe9895146f7AF43049ca1c1AE358B0541Ea49704);
    IERC20Like constant R = IERC20Like(0x183015a9bA6fF60230fdEaDc3F43b3D788b13e21);
    IIndexable constant rcbETH_c = IIndexable(0xD0Db31473CaAd65428ba301D2174390d11D0C788);
    IIndexable constant rcbETH_d = IIndexable(0x7beBe1D451291099D8e05fA2676412c09C96dFbC);
    IPositionManager constant PRM = IPositionManager(0x9AB6b21cDF116f611110b048987E58894786C244);

    string constant PATCHED_RUNTIME = "patch/runtime/0xd0db31473caad65428ba301d2174390d11d0c788.hex";
    uint256 constant R_SEED = 3405 ether;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_543_485);
        vm.label(address(cbETH), "cbETH");
        vm.label(address(R), "R");
        vm.label(address(rcbETH_c), "rcbETH_c");
        vm.label(address(rcbETH_d), "rcbETH_d");
        vm.label(address(PRM), "PRM");
    }

    function _applyPatch() internal {
        vm.etch(address(rcbETH_c), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploys the attack contract and gives it the same seeds as the original test.
    function _seededExploit() internal returns (RaftExploit exploit) {
        exploit = new RaftExploit();
        deal(address(cbETH), address(exploit), 1.5 ether);
        deal(address(R), address(exploit), R_SEED);
        vm.prank(address(PRM));
        rcbETH_d.mint(address(exploit), 3100 ether); // minimum position debt: 3,000 rcbETH-d
    }

    /// Control: on the original code the 1-wei deposits mint phantom collateral and the
    /// attacker borrows millions of R against it.
    function test_vulnerable_phantomCollateralBorrowsR() public {
        RaftExploit exploit = _seededExploit();
        uint256 rSupplyBefore = R.totalSupply();
        exploit.testExploit();
        uint256 profit = R.balanceOf(address(exploit)) - R_SEED;
        emit log_named_decimal_uint("vulnerable: rcbETH-c index after attack", rcbETH_c.currentIndex(), 18);
        emit log_named_decimal_uint("vulnerable: R minted to the attacker", R.totalSupply() - rSupplyBefore, 18);
        emit log_named_decimal_uint("vulnerable: attacker R profit", profit, 18);
        assertGt(profit, 6_000_000 ether, "vulnerable Raft should mint millions of R");
    }

    /// The patched token: the same attack reverts at its first 1-wei deposit and nothing
    /// is borrowed.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        RaftExploit exploit = _seededExploit();
        uint256 rSupplyBefore = R.totalSupply();
        uint256 prmCbEthBefore = cbETH.balanceOf(address(PRM));
        uint256 indexBefore = rcbETH_c.currentIndex();

        vm.expectRevert(abi.encodeWithSignature("NewICRLowerThanMCR(uint256)", 0));
        exploit.testExploit();

        emit log_named_decimal_uint("patched: attacker R balance", R.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: rcbETH-c collateral of attacker", rcbETH_c.balanceOf(address(exploit)), 18);
        assertEq(R.balanceOf(address(exploit)), R_SEED, "attacker must not gain R");
        assertEq(R.totalSupply(), rSupplyBefore, "no R minted");
        assertEq(rcbETH_c.balanceOf(address(exploit)), 0, "no phantom collateral");
        assertEq(cbETH.balanceOf(address(PRM)), prmCbEthBefore, "PositionManager keeps its cbETH");
        assertEq(rcbETH_c.currentIndex(), indexBefore, "index unchanged");
    }

    /// At the inflated index a 1-wei deposit is now worth zero shares (it was one whole
    /// share, ~67.45 cbETH, before the fix).
    function test_patched_subShareDepositMintsNothing() public {
        _applyPatch();
        address holder = makeAddr("holder");
        uint256 rawBefore = rcbETH_c.totalSupply() * 1e18 / rcbETH_c.currentIndex();
        vm.prank(address(PRM));
        rcbETH_c.mint(holder, 1);
        assertEq(rcbETH_c.balanceOf(holder), 0, "1 wei mints no share");
        assertEq(rcbETH_c.totalSupply() * 1e18 / rcbETH_c.currentIndex(), rawBefore, "raw supply unchanged");
    }

    /// The patch keeps positions working: deposit cbETH, borrow R, repay and withdraw.
    /// Recognized collateral never exceeds the deposit and loses less than one share.
    function test_patched_openBorrowRepayClose() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 deposit = 10 ether;
        uint256 borrow = 3500 ether;
        uint256 oneShare = rcbETH_c.currentIndex() / 1e18; // cbETH wei per raw share
        IPositionManager.ERC20PermitSignature memory noPermit;

        deal(address(cbETH), alice, deposit);
        vm.startPrank(alice);
        cbETH.approve(address(PRM), type(uint256).max);
        R.approve(address(PRM), type(uint256).max);
        PRM.managePosition(address(cbETH), alice, deposit, true, borrow, true, 1e18, noPermit);
        vm.stopPrank();

        uint256 collateral = rcbETH_c.balanceOf(alice);
        uint256 debt = rcbETH_d.balanceOf(alice);
        emit log_named_decimal_uint("patched: alice recognized collateral (cbETH)", collateral, 18);
        emit log_named_decimal_uint("patched: alice debt (R)", debt, 18);
        assertLe(collateral, deposit, "collateral never exceeds the deposit");
        assertGt(collateral + oneShare, deposit, "rounding loss below one share");
        assertEq(R.balanceOf(alice), borrow, "alice received the R she borrowed");
        assertGe(debt, borrow, "debt recorded");

        // Full repayment closes the position and returns the collateral.
        deal(address(R), alice, debt);
        vm.prank(alice);
        PRM.managePosition(address(cbETH), alice, 0, false, type(uint256).max, false, 0, noPermit);
        assertEq(rcbETH_d.balanceOf(alice), 0, "debt repaid");
        assertEq(rcbETH_c.balanceOf(alice), 0, "position closed");
        assertEq(cbETH.balanceOf(alice), collateral, "collateral returned");
    }
}
