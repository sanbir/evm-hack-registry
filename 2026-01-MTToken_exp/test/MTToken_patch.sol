// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.23;

// The PoC's own attack contract (AttackContract) and interfaces, reused unchanged.
import "./MTToken_exp.sol";

// Patch verification for the MT (MetaverseToken) fee over-charge (BSC, Jan 2026).
//
// The fix (patch/fix.diff): transactionFee() re-enables the author's commented-out
// `surplus` accounting and `require(transactFeeValue >= surplus)`, so the contractor
// payouts of a transfer can never exceed the 5% fee. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/MetaverseToken.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-01-MTToken_exp --match-path test/MTToken_patch.sol -vv

interface IMTPatch {
    function balanceOf(address account) external view returns (uint256);
    function isMinter(address account) external view returns (bool);
    function getContractorsFee(uint256 setType) external view returns (uint256[] memory fee, address[] memory add);
    function setContractorsFee(uint256[] calldata fee, address[] calldata add, uint256 setType) external;
}

interface IRouterBuy {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract MTTokenPatchTest is Test {
    uint256 constant FORK_BLOCK = 74_937_079;
    uint256 constant ATTACK_BLOCK = 74_937_080;
    uint256 constant ATTACK_TIMESTAMP = 1_768_205_155;

    string constant PATCHED_RUNTIME = "patch/runtime/0x2f3f25046ea518d1e524b8fb6147c656d6722ced.hex";

    address constant MT_ADDR = 0x2f3f25046Ea518d1E524B8fB6147c656D6722CeD;
    address constant USDT_ADDR = 0x55d398326f99059fF775485246999027B3197955;
    address constant PAIR_ADDR = 0xbf4707B7f9F53e3aAE29Bf2558CB373419Ef4D45;
    address constant ROUTER_ADDR = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address constant DIS = 0x34CE28c4a7D4a796beD899F5B3E5D88256a17A77; // `_dis` (isWhite dispatcher)
    // MetaverseToken storage: ERC20 (0-2), ERC20Detailed (3-5), MinterRole._minters (6),
    // ReentrancyGuard (7), ERC20Mintable: _limit (8), _transactFeeValue (9), ..., _dis (14).
    uint256 constant MINTERS_SLOT = 6;
    uint256 constant FEE_VALUE_SLOT = 9;
    uint256 constant DIS_SLOT = 14;
    // The fork state is sparse and holds no minter entry, so the admin step is simulated by
    // granting a test address the minter role.
    address constant ATTACKER_EOA = address(0x00000000000000000000000000000000BEeFbEef);

    IMTPatch constant mt = IMTPatch(MT_ADDR);
    IERC20 constant usdt = IERC20(USDT_ADDR);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.roll(ATTACK_BLOCK);
        vm.warp(ATTACK_TIMESTAMP);
        vm.label(MT_ADDR, "MT");
        vm.label(USDT_ADDR, "USDT");
        vm.label(PAIR_ADDR, "MT_USDT_Pair");
        vm.label(ROUTER_ADDR, "PancakeV2Router");
    }

    function _applyPatch() internal {
        vm.etch(MT_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The fork state already holds code at ATTACKER_EOA's first CREATE address (the original
    // test's testMTExploit hits CreateCollision there), so the PoC's AttackContract is deployed
    // with CREATE2 instead. Same contract, same owner, same calls.
    bytes32 constant SALT = keccak256("MTToken_patch");

    function _deployAttacker() internal returns (AttackContract attacker) {
        vm.prank(ATTACKER_EOA);
        attacker = new AttackContract{salt: SALT}(ATTACKER_EOA);
    }

    function _sumShares(uint256 setType) internal view returns (uint256 sum) {
        (uint256[] memory fee,) = mt.getContractorsFee(setType);
        for (uint256 i = 0; i < fee.length; i++) sum += fee[i];
    }

    /// Control: the unpatched MT lets the pair be over-debited and the pool is drained.
    function test_vulnerable_poolDrained() public {
        uint256 pairUsdtBefore = usdt.balanceOf(PAIR_ADDR);
        AttackContract attacker = _deployAttacker();
        vm.prank(ATTACKER_EOA);
        attacker.start();
        uint256 profit = usdt.balanceOf(ATTACKER_EOA);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", usdt.balanceOf(PAIR_ADDR), 18);
        assertEq(profit, 36_995_244_786_737_651_151_991, "vulnerable MT should be exploitable");
    }

    /// The patched MT: the same attack reverts at the pair's first MT payout and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(_sumShares(0), 4400, "on-chain setType 0 split is [1000, 1200, 2200]");

        uint256 pairUsdtBefore = usdt.balanceOf(PAIR_ADDR);
        uint256 pairMtBefore = mt.balanceOf(PAIR_ADDR);
        (uint112 r0Before, uint112 r1Before,) = IPancakeV2Pair(PAIR_ADDR).getReserves();

        AttackContract attacker = _deployAttacker();
        vm.prank(ATTACKER_EOA);
        vm.expectRevert(bytes("Pancake: TRANSFER_FAILED"));
        attacker.start();

        (uint112 r0After, uint112 r1After,) = IPancakeV2Pair(PAIR_ADDR).getReserves();
        emit log_named_decimal_uint("patched: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after", usdt.balanceOf(PAIR_ADDR), 18);
        emit log_named_decimal_uint("patched: pair MT after", mt.balanceOf(PAIR_ADDR), 18);
        assertEq(usdt.balanceOf(ATTACKER_EOA), 0, "attacker must not profit");
        assertEq(usdt.balanceOf(PAIR_ADDR), pairUsdtBefore, "pool keeps its USDT");
        assertEq(mt.balanceOf(PAIR_ADDR), pairMtBefore, "pool keeps its MT");
        assertEq(r0After, r0Before, "MT reserve unchanged");
        assertEq(r1After, r1Before, "USDT reserve unchanged");
    }

    function _buy(address buyer, uint256 usdtIn) internal {
        deal(USDT_ADDR, buyer, usdtIn);
        address[] memory path = new address[](2);
        path[0] = USDT_ADDR;
        path[1] = MT_ADDR;
        vm.startPrank(buyer);
        usdt.approve(ROUTER_ADDR, usdtIn);
        IRouterBuy(ROUTER_ADDR).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            usdtIn, 0, path, buyer, block.timestamp
        );
        vm.stopPrank();
    }

    /// With a split that partitions the fee (sum <= 100), the patched MT trades normally:
    /// an honest buy debits the pair exactly the MT it pays out, the buyer gets 95%, the fee
    /// wallets share exactly 5%, and the pair's reserve still equals its balance.
    function test_patched_buyWithValidSplitDebitsPairExactly() public {
        _applyPatch();
        // Check the slot map against known values before writing the minter role.
        assertEq(uint256(vm.load(MT_ADDR, bytes32(FEE_VALUE_SLOT))), 5, "_transactFeeValue slot");
        assertEq(address(uint160(uint256(vm.load(MT_ADDR, bytes32(DIS_SLOT))))), DIS, "_dis slot");
        address minter = makeAddr("minter");
        vm.store(MT_ADDR, keccak256(abi.encode(minter, MINTERS_SLOT)), bytes32(uint256(1)));
        assertTrue(mt.isMinter(minter), "test minter");

        (, address[] memory wallets) = mt.getContractorsFee(0);
        uint256[] memory split = new uint256[](3);
        split[0] = 20;
        split[1] = 30;
        split[2] = 50;
        vm.prank(minter);
        mt.setContractorsFee(split, wallets, 0);
        assertEq(_sumShares(0), 100);

        address buyer = makeAddr("buyer");
        uint256 pairMtBefore = mt.balanceOf(PAIR_ADDR);
        uint256 walletsBefore = mt.balanceOf(wallets[0]) + mt.balanceOf(wallets[1]) + mt.balanceOf(wallets[2]);

        _buy(buyer, 1_000 ether);

        uint256 pairDebit = pairMtBefore - mt.balanceOf(PAIR_ADDR);
        uint256 got = mt.balanceOf(buyer);
        uint256 fees = mt.balanceOf(wallets[0]) + mt.balanceOf(wallets[1]) + mt.balanceOf(wallets[2]) - walletsBefore;
        emit log_named_decimal_uint("patched: pair MT debited", pairDebit, 18);
        emit log_named_decimal_uint("patched: buyer MT received", got, 18);
        emit log_named_decimal_uint("patched: fee wallets MT received", fees, 18);

        assertGt(got, 0, "buyer receives MT");
        assertEq(pairDebit, got + fees, "pair debited exactly what it paid out");
        // Each wallet's share rounds down, so the wallets may get a few wei less than 5%.
        assertApproxEqAbs(fees, pairDebit * 5 / 100, 3, "fee wallets share the 5% fee");
        assertLe(pairDebit * 95, got * 100, "pair loses at most the buyer's MT plus the 5% fee");
        (uint112 r0,,) = IPancakeV2Pair(PAIR_ADDR).getReserves();
        assertEq(uint256(r0), mt.balanceOf(PAIR_ADDR), "reserve matches balance: nothing for skim/sync");
    }

    /// With the on-chain over-100% split still in storage, the patched MT refuses an honest buy
    /// too (instead of silently taking 315% of it from the pair) until a minter fixes the split.
    function test_patched_honestBuyRefusedWhileSplitInvalid() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        uint256 pairMtBefore = mt.balanceOf(PAIR_ADDR);
        deal(USDT_ADDR, buyer, 1_000 ether);
        address[] memory path = new address[](2);
        path[0] = USDT_ADDR;
        path[1] = MT_ADDR;
        vm.startPrank(buyer);
        usdt.approve(ROUTER_ADDR, 1_000 ether);
        vm.expectRevert(bytes("Pancake: TRANSFER_FAILED"));
        IRouterBuy(ROUTER_ADDR).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1_000 ether, 0, path, buyer, block.timestamp
        );
        vm.stopPrank();
        assertEq(mt.balanceOf(PAIR_ADDR), pairMtBefore, "pair not over-debited");
        assertEq(usdt.balanceOf(buyer), 1_000 ether, "buyer keeps their USDT");
    }
}
