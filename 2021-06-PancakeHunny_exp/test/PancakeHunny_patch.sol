// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";
import "./../interface.sol";

// Patch verification for the PancakeHunny (June 2021) HUNNY over-mint.
//
// The fix (patch/fix.diff) comes from the repaired HunnyMinter that PancakeHunny published
// after the incident (HunnyFinance/hunny, contracts/hunny/legacy/HunnyMinter.sol and
// PancakeSwap.sol): mintFor zaps `feeSum` instead of `balanceOf(this)`, the zap helpers
// add only the HUNNY/WBNB they just swapped into (balance deltas), and the mint is skipped
// when it rounds to zero. The mint is still sized from the value of the LP that the zap
// produced, which now comes from the fee alone (see the Fix section for why the
// repository's Chainlink-based valuation line is not used).
//
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with
// the on-chain HunnyMinter's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2021-06-PancakeHunny_exp --match-path test/PancakeHunny_patch.sol -vv

interface ICakeFlipVaultP {
    function getReward() external;
    function earned(address) external view returns (uint256);
    function deposit(uint256 amount) external;
    function balanceOf(address) external view returns (uint256);
}

contract PancakeHunnyPatchTest is Test {
    IPancakeRouter constant ROUTER = IPancakeRouter(payable(0x10ED43C718714eb63d5aA57B78B54704E256024E));
    address constant MINTER = 0x109Ea28dbDea5E6ec126FbC8c33845DFe812a300;
    ICakeFlipVaultP constant VAULT = ICakeFlipVaultP(0x12180BB36DdBce325b3be0c087d61Fce39b8f5A4);
    address constant STAKER = 0x515Fb5a7032CdD688B292086cf23280bEb9E31B6;
    IWBNB constant WBNB = IWBNB(payable(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c));
    IERC20 constant CAKE = IERC20(0x0E09FaBB73Bd3Ade0a17ECC321fD13a19e81cE82);
    IERC20 constant HUNNY = IERC20(0x565b72163f17849832A692A3c5928cc502f46D69);

    uint256 constant DONATION = 59_880_957_483_227_401_400; // 59.88 CAKE, as in the PoC
    string constant PATCHED_RUNTIME = "patch/runtime/0x109ea28dbdea5e6ec126fbc8c33845dfe812a300.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 7_962_338);
        vm.label(MINTER, "HunnyMinter");
        vm.label(address(VAULT), "CakeFlipVault");
        vm.label(STAKER, "staker");
    }

    function _applyPatch() internal {
        vm.etch(MINTER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Harvest as the staker (the vault calls minter.mintFor). Returns the HUNNY minted to it.
    function _harvest() internal returns (uint256 hunnyMinted) {
        uint256 before = HUNNY.balanceOf(STAKER);
        vm.prank(STAKER);
        VAULT.getReward();
        hunnyMinted = HUNNY.balanceOf(STAKER) - before;
    }

    /// The PoC's attack (test/PancakeHunny_exp.sol): buy CAKE with 5.752 BNB, donate
    /// 59.88 CAKE to the minter, then harvest as the staker. Returns the HUNNY minted to
    /// the staker by getReward().
    function _attack() internal returns (uint256 hunnyMinted) {
        vm.deal(address(this), 5.752 ether);
        address[] memory path = new address[](2);
        path[0] = address(WBNB);
        path[1] = address(CAKE);
        ROUTER.swapExactETHForTokens{value: 5.752 ether}(0, path, address(this), 1_622_687_689);
        CAKE.transfer(MINTER, DONATION);
        hunnyMinted = _harvest();
    }

    /// Control: the original minter mints ~10,420 HUNNY from the donation.
    function test_vulnerable_donationInflatesMint() public {
        uint256 supplyBefore = HUNNY.totalSupply();
        uint256 minted = _attack();
        emit log_named_decimal_uint("vulnerable: HUNNY minted to staker", minted, 18);
        emit log_named_decimal_uint("vulnerable: HUNNY supply increase", HUNNY.totalSupply() - supplyBefore, 18);
        assertGt(minted, 10_000 ether, "the donation should inflate the mint");
    }

    /// The patched minter: the same attack mints only the reward for the real fee,
    /// exactly what an honest harvest without the donation mints.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 snap = vm.snapshotState();
        uint256 honest = _harvest();
        vm.revertToState(snap);

        uint256 supplyBefore = HUNNY.totalSupply();
        uint256 minted = _attack();
        emit log_named_uint("patched: HUNNY minted to staker (wei)", minted);
        emit log_named_uint("patched: HUNNY minted without the donation (wei)", honest);
        emit log_named_uint("patched: HUNNY supply increase (wei)", HUNNY.totalSupply() - supplyBefore);
        emit log_named_decimal_uint("patched: donated CAKE left unused in minter", CAKE.balanceOf(MINTER), 18);
        assertEq(minted, honest, "the donation must not change the mint");
        assertLt(minted, 1e12, "no inflated mint (dust for a 95068-wei fee)");
        assertLt(HUNNY.totalSupply() - supplyBefore, 1e12, "no HUNNY supply inflation");
    }

    /// An honest harvest (no donation) still works and mints the same HUNNY as the
    /// original minter, and the fee is still zapped into HUNNY-BNB LP for the pool.
    function test_patched_honestHarvestUnchanged() public {
        uint256 snap = vm.snapshotState();
        uint256 cakeBefore = CAKE.balanceOf(STAKER);
        uint256 original = _harvest();
        uint256 cakeRewardOriginal = CAKE.balanceOf(STAKER) - cakeBefore;
        vm.revertToState(snap);

        _applyPatch();
        IERC20 lp = IERC20(0x36118142F8C21a1F3fd806D4A34F56f51F33504F); // HUNNY-BNB LP
        address pool = 0x389D2719a9Bcc29583Db89FD9454ADe9e57CD18d; // hunnyPool
        uint256 lpBefore = lp.balanceOf(pool);
        uint256 patched = _harvest();
        uint256 cakeRewardPatched = CAKE.balanceOf(STAKER) - cakeBefore;
        emit log_named_uint("original minter: HUNNY minted (wei)", original);
        emit log_named_uint("patched minter:  HUNNY minted (wei)", patched);
        emit log_named_uint("patched: HUNNY-BNB LP sent to hunnyPool (wei)", lp.balanceOf(pool) - lpBefore);
        assertGt(patched, 0, "harvest still mints a reward");
        assertEq(patched, original, "same reward as the original minter for an honest harvest");
        assertEq(cakeRewardPatched, cakeRewardOriginal, "staker gets the same CAKE");
        assertGt(lp.balanceOf(pool) - lpBefore, 0, "fee still zapped into LP for the pool");
    }

    /// The zap now uses only the HUNNY and WBNB it swapped the fee into, so HUNNY/WBNB
    /// parked in the minter cannot inflate the LP (and with it the mint) either.
    function test_patched_hunnyWbnbDonationIgnored() public {
        _applyPatch();
        uint256 snap = vm.snapshotState();
        uint256 honest = _harvest();
        vm.revertToState(snap);

        deal(address(HUNNY), MINTER, 1_000 ether);
        vm.deal(address(this), 10 ether);
        WBNB.deposit{value: 10 ether}();
        WBNB.transfer(MINTER, 10 ether);
        uint256 minted = _harvest();
        emit log_named_uint("patched: HUNNY minted with 1,000 HUNNY + 10 WBNB parked in minter (wei)", minted);
        assertEq(minted, honest, "parked HUNNY/WBNB must not change the mint");
    }

    receive() external payable {}
}
