// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {GDCExploit, ReferralPush, ReferralSwap, IERC20, IWBNB, IGDC, IPair, IReferrals, IMain} from "./GDC_exp.sol";

// Patch verification for the GDC referral-callback reserve rewrite (BSC, 2026-11-09).
//
// GDCToken (0x39a9…7777) is verified on BscScan, but the Playground bundle was built while it was
// not, so this patch is forge-only. patch/runtime/<GDC>.hex is the patched GDCToken.sol
// (patch/src/GDCToken.sol) compiled with the verified settings (solc 0.8.35, via-IR, 200 runs,
// shanghai; the unpatched source reproduces the on-chain runtime byte for byte) with the four
// on-chain immutables (referrals, nodeReserve, operationAccount, pair) copied in.
//
// The fix moves GDCMain.onSellRewards, which calls the seller's uplines with a 50,000 gas BNB
// stipend, from before the sell's reserve-floor burn / extra deflation to after it. The burn now
// reads and syncs reserves no upline code has touched.
//
// Run offline: _shared/run_poc.sh 2026-11-GDC_exp -vv

interface IRouterSell {
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
    function swapTokensForExactTokens(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory);
}

contract GDC_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x39a90d082e19bd2ac30da6964d3d2fda50077777.hex";

    uint256 internal constant SELL = 41_047.699_284_897_040_065_42 ether;
    address internal constant ATTACKER = 0x09343312e8a2Fd4F8C8EE130a7715587aB21125F;
    IPair internal constant PAIR = IPair(0xe3349Ca6AC1656e02B20b8d5a4C095e28255eb0A);
    IWBNB internal constant WBNB = IWBNB(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IGDC internal constant GDC = IGDC(0x39a90d082e19bD2AC30DA6964D3d2FDa50077777);
    IReferrals internal constant REFS = IReferrals(0xD3Ba7d944544d3416131663919580e039294130E);
    address internal constant MAIN = 0x8955Be303f033a837f7C3c407e0B2b3f9bC4fD5C;
    IRouterSell internal constant ROUTER = IRouterSell(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 132_546_182);
        vm.label(address(GDC), "GDCToken");
        vm.label(address(PAIR), "GDC/WBNB pair");
        vm.label(MAIN, "GDCMain");
    }

    function _applyPatch() internal {
        vm.etch(address(GDC), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // ---------------------------------------------------------------------------------------
    // The attack from test/GDC_exp.sol (testExploit), split so it can run against both versions.
    // ---------------------------------------------------------------------------------------

    function _deposit(
        address who
    ) internal {
        vm.deal(who, 1 ether);
        vm.prank(who, who);
        (bool ok,) = MAIN.call{value: 0.1 ether}("");
        require(ok, "deposit");
    }

    // Same tree as the PoC: refB under the root, refA + two extras under refB, the seller under
    // refA, each deposits 0.1 BNB so refA qualifies for level 1 and refB for level 2. Then the
    // seller receives the attacker EOA's GDC, two blocks / 62 seconds after the deposits.
    function _bindAndDeposit(address seller, address refA, address refB, uint256 gdcAmount) internal {
        address root = REFS.rootAddress();
        address extra1 = makeAddr("extra1");
        address extra2 = makeAddr("extra2");
        vm.prank(refB, refB);
        REFS.bindReferral(root);
        vm.prank(refA, refA);
        REFS.bindReferral(refB);
        vm.prank(extra1, extra1);
        REFS.bindReferral(refB);
        vm.prank(extra2, extra2);
        REFS.bindReferral(refB);
        vm.prank(seller, seller);
        REFS.bindReferral(refA);
        _deposit(refB);
        _deposit(extra1);
        _deposit(extra2);
        _deposit(refA);
        _deposit(seller);
        assertEq(IMain(MAIN).effectiveReferralCount(refA), 1, "refA qualifies for level 1");
        assertEq(IMain(MAIN).effectiveReferralCount(refB), 3, "refB qualifies for level 2");

        vm.warp(block.timestamp + 31);
        vm.roll(block.number + 1);
        vm.prank(ATTACKER, ATTACKER);
        require(IERC20(address(GDC)).transfer(seller, gdcAmount), "move gdc");
        vm.warp(block.timestamp + 31);
        vm.roll(block.number + 1);
    }

    function _delegate(address seller, address refA, uint256 refAKey, address refB, uint256 refBKey) internal {
        ReferralPush push = new ReferralPush(seller);
        ReferralSwap pull = new ReferralSwap(refA);
        vm.signAndAttachDelegation(address(push), refAKey);
        vm.prank(refA, refA);
        ReferralPush(payable(refA)).poke();
        vm.signAndAttachDelegation(address(pull), refBKey);
        vm.prank(refB, refB);
        ReferralSwap(payable(refB)).poke();
    }

    struct Attack {
        address seller;
        address refA;
        GDCExploit exploit;
    }

    function _prepareAttack() internal returns (Attack memory a) {
        a.seller = makeAddr("seller");
        (address refA, uint256 refAKey) = makeAddrAndKey("refA");
        (address refB, uint256 refBKey) = makeAddrAndKey("refB");
        a.refA = refA;
        _bindAndDeposit(a.seller, refA, refB, SELL);
        _delegate(a.seller, refA, refAKey, refB, refBKey);
        address[] memory upline = REFS.getReferrals(a.seller, 2);
        assertEq(upline[0], refA, "level 1 is the push callback");
        assertEq(upline[1], refB, "level 2 is the swap callback");

        vm.startPrank(a.seller, a.seller);
        a.exploit = new GDCExploit(refA);
        require(IERC20(address(GDC)).approve(address(a.exploit), type(uint256).max), "approve");
        vm.stopPrank();
    }

    function _sweep(address seller, address refA) internal {
        uint256 idle = WBNB.balanceOf(refA);
        if (idle == 0) return;
        vm.prank(refA, refA);
        require(WBNB.transfer(seller, idle), "sweep A");
        vm.prank(seller, seller);
        WBNB.withdraw(idle);
    }

    /// Control: on the original GDCToken the callbacks rewrite the reserves and the pair is drained.
    function test_vulnerable_pairDrained() public {
        uint256 pairWbnbBefore = WBNB.balanceOf(address(PAIR));
        Attack memory a = _prepareAttack();
        uint256 sellerBefore = a.seller.balance;

        vm.prank(a.seller, a.seller);
        a.exploit.attack();
        _sweep(a.seller, a.refA);

        uint256 profit = a.seller.balance - sellerBefore;
        uint256 pairLoss = pairWbnbBefore - WBNB.balanceOf(address(PAIR));
        emit log_named_decimal_uint("vulnerable: seller BNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair WBNB loss", pairLoss, 18);
        assertEq(pairLoss, 51.225_608_092_426_029_503 ether, "pair WBNB");
        assertEq(profit, 37.745_954_125_452_158_109 ether, "profit");
    }

    /// Patched: the same attack (same contracts, same calls, same block) reverts; the pair keeps
    /// its WBNB and the seller keeps the GDC and gains nothing. The floor burn now runs on the
    /// honest post-tax reserves (about 20,987,686 GDC left in the pair); only then do the uplines
    /// run. Referral A pushes all 807,545.9 WBNB it holds, referral B buys 20,946,638 GDC with it
    /// at the constant-product price and sends it to 0xdead, and the 30% excess swap returns only
    /// 186,361.7 WBNB. The exploit is ~619k WBNB short, so `WBNB.withdraw(borrow)` (510,342.6 WBNB)
    /// reverts with empty data and the whole transaction unwinds.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWbnbBefore = WBNB.balanceOf(address(PAIR));
        Attack memory a = _prepareAttack();
        uint256 sellerBnbBefore = a.seller.balance;
        uint256 sellerGdcBefore = GDC.balanceOf(a.seller);
        assertEq(sellerGdcBefore, SELL);

        vm.prank(a.seller, a.seller);
        vm.expectRevert(bytes(""));
        a.exploit.attack();

        emit log_named_decimal_uint("patched: pair WBNB", WBNB.balanceOf(address(PAIR)), 18);
        emit log_named_decimal_uint("patched: seller BNB", a.seller.balance, 18);
        assertGe(WBNB.balanceOf(address(PAIR)), pairWbnbBefore, "pair keeps its WBNB");
        assertEq(a.seller.balance, sellerBnbBefore, "seller gains nothing");
        assertEq(GDC.balanceOf(a.seller), SELL, "seller keeps the GDC");
        assertEq(WBNB.balanceOf(a.refA), 0, "no WBNB parked on referral A");
    }

    // ---------------------------------------------------------------------------------------
    // Honest sells: plain-EOA uplines, sell through the Pancake router as the GDC UI does.
    // ---------------------------------------------------------------------------------------

    struct SellResult {
        uint256 sellerBnb;
        uint256 refABnb;
        uint256 refBBnb;
        uint112 reserveGdc;
        uint112 reserveWbnb;
        uint256 pairGdcBalance;
    }

    // Optionally pin the pair on its 21,000,000 GDC floor first (a buy sent to 0xdead, the only
    // buy the token allows), so the sell takes the reserve-floor branch the exploit used.
    function _honestSell(bool floorMode, uint256 amount) internal returns (SellResult memory r) {
        address seller = makeAddr("honestSeller");
        address refA = makeAddr("honestRefA");
        address refB = makeAddr("honestRefB");
        _bindAndDeposit(seller, refA, refB, amount);

        if (floorMode) {
            address buyer = makeAddr("floorBuyer");
            vm.deal(buyer, 10_000 ether);
            vm.startPrank(buyer, buyer);
            WBNB.deposit{value: 10_000 ether}();
            WBNB.approve(address(ROUTER), type(uint256).max);
            address[] memory buyPath = new address[](2);
            buyPath[0] = address(WBNB);
            buyPath[1] = address(GDC);
            uint256 aboveFloor = GDC.balanceOf(address(PAIR)) - GDC.LP_MIN_BALANCE();
            ROUTER.swapTokensForExactTokens(aboveFloor, 10_000 ether, buyPath, DEAD, block.timestamp);
            vm.stopPrank();
            assertEq(GDC.balanceOf(address(PAIR)), GDC.LP_MIN_BALANCE(), "pair on the floor");
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 3);
        }

        uint256 sellerBefore = seller.balance;
        uint256 refABefore = refA.balance;
        uint256 refBBefore = refB.balance;
        address[] memory path = new address[](2);
        path[0] = address(GDC);
        path[1] = address(WBNB);
        vm.startPrank(seller, seller);
        IERC20(address(GDC)).approve(address(ROUTER), amount);
        ROUTER.swapExactTokensForETHSupportingFeeOnTransferTokens(amount, 0, path, seller, block.timestamp);
        vm.stopPrank();

        r.sellerBnb = seller.balance - sellerBefore;
        r.refABnb = refA.balance - refABefore;
        r.refBBnb = refB.balance - refBBefore;
        (r.reserveGdc, r.reserveWbnb,) = PAIR.getReserves();
        r.pairGdcBalance = GDC.balanceOf(address(PAIR));
    }

    function _assertSameSell(bool floorMode, uint256 amount) internal {
        uint256 snap = vm.snapshotState();
        SellResult memory orig = _honestSell(floorMode, amount);
        vm.revertToState(snap);
        _applyPatch();
        SellResult memory pat = _honestSell(floorMode, amount);

        emit log_named_decimal_uint("patched: seller BNB out", pat.sellerBnb, 18);
        emit log_named_decimal_uint("patched: level-1 referral BNB", pat.refABnb, 18);
        emit log_named_decimal_uint("patched: level-2 referral BNB", pat.refBBnb, 18);
        assertGt(pat.sellerBnb, 0, "seller is paid");
        assertGt(pat.refABnb, 0, "level-1 upline is paid");
        assertGt(pat.refBBnb, 0, "level-2 upline is paid");
        assertEq(pat.sellerBnb, orig.sellerBnb, "same seller payout as the original");
        assertEq(pat.refABnb, orig.refABnb, "same level-1 reward");
        assertEq(pat.refBBnb, orig.refBBnb, "same level-2 reward");
        assertEq(pat.reserveGdc, orig.reserveGdc, "same GDC reserve");
        assertEq(pat.reserveWbnb, orig.reserveWbnb, "same WBNB reserve");
        assertEq(pat.pairGdcBalance, orig.pairGdcBalance, "same pair GDC balance");
    }

    /// Patched: a normal taxed sell (extra-deflation branch) pays the seller and both uplines
    /// exactly what the original contract pays.
    function test_patched_honestSellPaysSellerAndUplines() public {
        _assertSameSell(false, 10_000 ether);
    }

    /// Patched: the same holds for a sell on the reserve floor (the branch the exploit used).
    function test_patched_floorSellPaysSellerAndUplines() public {
        _assertSameSell(true, 10_000 ether);
    }
}
