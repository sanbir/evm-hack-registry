// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {BzxYFIExploit} from "./2023-12-bZx.sol";

// Patch verification for the bZx iYFI donation / share-price inflation (Dec 2023).
//
// The fix (patch/fix.diff) is the iToken part of bZx/Ooki's own "Disallow donation" commit
// (OokiTrade/contractsV2 243894e, PR #335): the pool's underlying is no longer read with
// `balanceOf(this)` but tracked in `internalBalanceOf` (the former `baseRate_UNUSED` slot),
// which only moves when the iToken itself transfers the loan token in or out. A plain
// `transfer` to the iToken is not counted, so it cannot move `tokenPrice()`.
// The patched runtime in patch/runtime/<address>.hex is the patched LoanTokenLogicStandard
// source compiled with the on-chain contract's exact settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// iYFI and iWBTC both delegatecall into that logic address (iETH uses LoanTokenLogicWeth).
//
// Run: _shared/run_poc.sh 2023-12-bZx_exp --match-path test/bZx_patch.sol -vv

interface ILoanTokenView {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function tokenPrice() external view returns (uint256);
    function mint(address receiver, uint256 depositAmount) external returns (uint256);
    function burn(address receiver, uint256 burnAmount) external returns (uint256);
}

interface ILoanTokenPatched is ILoanTokenView {
    function internalBalanceOf() external view returns (uint256);
    function consume(uint256 consumeAmount) external;
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

contract BzxPatchTest is Test {
    ILoanTokenPatched constant iYFI = ILoanTokenPatched(0x7F3Fe9D492A9a60aEBb06d82cBa23c6F32CAd10b);
    ILoanTokenPatched constant iWBTC = ILoanTokenPatched(0x2ffa85f655752fB2aCB210287c60b9ef335f5b6E);
    address constant iETH = 0xB983E01458529665007fF7E0CDdeCDB74B967Eb6;
    address constant LOGIC = 0x624f7f89414011b276C60EA2337bFba936D1CbBE; // LoanTokenLogicStandard
    address constant BZX = 0xD8Ee69652E4e4838f2531732a46d1f7F584F0b7f; // bZxProtocol (authorized caller of consume)
    IERC20Min constant YFI = IERC20Min(0x0bc529c00C6401aEF6D220BE8C6Ea1667F6Ad93e);
    IERC20Min constant WETH = IERC20Min(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20Min constant WBTC = IERC20Min(0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599);
    address constant ORIGINAL_ATTACK_CONTRACT = 0x03b7Bb750A974e0BD34795013F66B669f4110e54;
    string constant PATCHED_RUNTIME = "patch/runtime/0x624f7f89414011b276c60ea2337bfba936d1cbbe.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_695_728);
        vm.label(address(iYFI), "iYFI");
        vm.label(address(iWBTC), "iWBTC");
        vm.label(iETH, "iETH");
        vm.label(LOGIC, "LoanTokenLogicStandard");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The governance step that shipped with the fix (OOIP-21 `proposal.py`): after `setTarget`,
    /// `consume(2**256-1)` seeds `internalBalanceOf` with the pool's current token balance.
    /// The Playground does not run it (it replays only the fork state), so the main test
    /// below runs without it, exactly like the Playground; this helper is for the others.
    function _migrate() internal {
        vm.startPrank(BZX);
        iYFI.consume(type(uint256).max);
        iWBTC.consume(type(uint256).max);
        vm.stopPrank();
    }

    /// The Playground's attack: the unrecorded setup step (burn the original attack contract's
    /// 5-wei iYFI position, paying out to the exploit), then attack().
    function _deployAndPrepare() internal returns (BzxYFIExploit exploit) {
        exploit = new BzxYFIExploit();
        vm.prank(ORIGINAL_ATTACK_CONTRACT);
        iYFI.burn(address(exploit), 5);
    }

    /// Control: on the original logic the donation inflates the 5-wei iYFI position and the
    /// exploit drains iETH and iWBTC.
    function test_vulnerable_donationDrainsPools() public {
        uint256 ethPoolBefore = WETH.balanceOf(iETH);
        uint256 wbtcPoolBefore = WBTC.balanceOf(address(iWBTC));
        BzxYFIExploit exploit = _deployAndPrepare();
        exploit.attack();
        uint256 profit = WETH.balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: exploit WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: iETH WETH lost", ethPoolBefore - WETH.balanceOf(iETH), 18);
        emit log_named_decimal_uint("vulnerable: iWBTC WBTC lost", wbtcPoolBefore - WBTC.balanceOf(address(iWBTC)), 8);
        assertEq(profit, 42_027_208_518_991_148_756, "PoC profit");
        assertEq(WETH.balanceOf(iETH), 0, "iETH drained");
        assertEq(WBTC.balanceOf(address(iWBTC)), 0, "iWBTC drained");
    }

    /// Patched (Playground state): the same attack reverts at the iETH borrow, because the
    /// donated YFI does not count toward iYFI's price; nothing leaves the pools.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 ethPoolBefore = WETH.balanceOf(iETH);
        uint256 wbtcPoolBefore = WBTC.balanceOf(address(iWBTC));
        uint256 pairYfiBefore = YFI.balanceOf(0x088ee5007C98a9677165D78dD2109AE4a3D04d0C);
        BzxYFIExploit exploit = _deployAndPrepare();
        vm.expectRevert(bytes(REVERT_REASON));
        exploit.attack();
        emit log_named_decimal_uint("patched: iETH WETH after", WETH.balanceOf(iETH), 18);
        emit log_named_decimal_uint("patched: iWBTC WBTC after", WBTC.balanceOf(address(iWBTC)), 8);
        emit log_named_decimal_uint("patched: iYFI tokenPrice", iYFI.tokenPrice(), 18);
        assertEq(WETH.balanceOf(iETH), ethPoolBefore, "iETH keeps its WETH");
        assertEq(WBTC.balanceOf(address(iWBTC)), wbtcPoolBefore, "iWBTC keeps its WBTC");
        assertEq(WETH.balanceOf(address(exploit)), 0, "no profit");
        assertEq(YFI.balanceOf(0x088ee5007C98a9677165D78dD2109AE4a3D04d0C), pairYfiBefore, "flash swap unwound");
    }

    /// Patched + the migration bZx ran with it: the attack is blocked the same way.
    function test_patched_exploitBlockedAfterMigration() public {
        _applyPatch();
        _migrate();
        uint256 ethPoolBefore = WETH.balanceOf(iETH);
        uint256 wbtcPoolBefore = WBTC.balanceOf(address(iWBTC));
        BzxYFIExploit exploit = _deployAndPrepare();
        emit log_named_uint("migrated: iYFI internalBalanceOf after setup burn", iYFI.internalBalanceOf());
        vm.expectRevert(bytes(REVERT_REASON));
        exploit.attack();
        assertEq(WETH.balanceOf(iETH), ethPoolBefore, "iETH keeps its WETH");
        assertEq(WBTC.balanceOf(address(iWBTC)), wbtcPoolBefore, "iWBTC keeps its WBTC");
        assertEq(WETH.balanceOf(address(exploit)), 0, "no profit");
    }

    /// Patched: an honest deposit mints at the right price, a donation no longer moves the
    /// price, and the depositor redeems exactly what was deposited.
    function test_patched_mintBurnAndDonationIgnored() public {
        _applyPatch();
        _migrate();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(YFI), alice, 1 ether);
        deal(address(YFI), bob, 10 ether);

        uint256 priceBefore = iYFI.tokenPrice();
        vm.startPrank(alice);
        YFI.approve(address(iYFI), type(uint256).max);
        uint256 minted = iYFI.mint(alice, 1 ether);
        vm.stopPrank();
        assertEq(minted, uint256(1 ether) * 1e18 / priceBefore, "mint at tokenPrice");
        uint256 internalAfterMint = iYFI.internalBalanceOf();

        // Bob donates 10 YFI straight to the pool: neither the tracked balance nor the price moves.
        vm.prank(bob);
        YFI.transfer(address(iYFI), 10 ether);
        assertEq(iYFI.internalBalanceOf(), internalAfterMint, "donation not counted");
        assertEq(iYFI.tokenPrice(), priceBefore, "price unchanged by donation");
        emit log_named_decimal_uint("patched: iYFI tokenPrice before/after a 10 YFI donation", iYFI.tokenPrice(), 18);

        vm.prank(alice);
        uint256 paid = iYFI.burn(alice, minted);
        emit log_named_decimal_uint("patched: alice redeems YFI", paid, 18);
        assertEq(paid, 1 ether, "alice gets her deposit back, not a share of the donation");
        assertEq(YFI.balanceOf(alice), 1 ether);
        assertEq(iYFI.balanceOf(alice), 0);
        assertEq(iYFI.internalBalanceOf(), internalAfterMint - 1 ether, "tracked balance follows the payout");
    }

    string constant REVERT_REASON = "collateral insufficient";
}
