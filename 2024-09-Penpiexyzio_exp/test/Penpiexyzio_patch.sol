// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import "../interface.sol";
// The DeFiHackLabs attack contract (and the address constants) from the original PoC,
// reused unchanged so the same attack runs against both versions.
import {
    Attacker,
    Interfaces,
    agETH,
    rswETH,
    balancerVault,
    PENDLE_LPT_0x6010,
    PENDLE_LPT_0x038c,
    PendleMarketDepositHelper_0x1c1f,
    MasterPenpie,
    PendleYieldContractFactory,
    PendleMarketFactoryV3,
    PendleMarketRegisterHelper,
    PendleStaking_0x6e79
} from "./Penpiexyzio_exp.sol";

// Patch verification for the Penpie (Sep 2024) fake-market reward inflation.
//
// The fix (patch/fix.diff): PendleStaking's batchHarvestMarketRewards() and
// harvestMarketReward() take the contract's existing `nonReentrant` lock, as Penpie's
// post-incident PendleStaking implementation does. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// It is etched over the PendleStaking implementation behind the proxy 0x6E79…3652.
//
// Run: _shared/run_poc.sh 2024-09-Penpiexyzio_exp -vv

contract PenpiePatchTest is Test {
    address constant PENDLE_STAKING_IMPL = 0xFF51c6b493c1E4Df4e491865352353EAdff0f9f8;
    string constant PATCHED_RUNTIME = "patch/runtime/0xff51c6b493c1e4df4e491865352353eadff0f9f8.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20_671_878 - 1);
        vm.label(PendleStaking_0x6e79, "PendleStaking");
        vm.label(PENDLE_STAKING_IMPL, "PendleStakingImpl");
        _skipDumpedCreates(PendleStaking_0x6e79); // creates the new pool's receipt token
        _skipDumpedCreates(MasterPenpie); // creates the new pool's rewarder
    }

    /// The anvil dump already holds code at the next CREATE addresses of some deployers
    /// (contracts created later by the recorded run), so registering a new pool would hit
    /// CreateCollision. Skip those used addresses by advancing the deployer's nonce. This
    /// only repairs the test environment; it changes no contract code or balances.
    function _skipDumpedCreates(address deployer) internal {
        uint64 n = vm.getNonce(deployer);
        uint64 start = n;
        while (vm.computeCreateAddress(deployer, n).code.length > 0 && n < start + 32) n++;
        if (n != start) vm.setNonce(deployer, n);
    }

    function _applyPatch() internal {
        vm.etch(PENDLE_STAKING_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The two transactions of the original PoC, up to (not including) attack().
    function _setUpAttack() internal returns (Attacker attacker) {
        // CREATE2: the fork state already has code at this test contract's first CREATE
        // address (the original testPoC_A fails with CreateCollision for that reason).
        attacker = new Attacker{salt: bytes32(uint256(0xbeef))}();
        attacker.createMarket(); // tx 1: fake market created, registered, ~100% staked
        vm.roll(block.number + 1); // pass PendleMarketV3's `lastRewardBlock != block.number`
    }

    /// Control: on the original code the attack nets ~1,367.72 agETH + ~901.79 rswETH.
    function test_vulnerable_attackerProfits() public {
        Attacker attacker = _setUpAttack();
        attacker.attack();
        uint256 agProfit = IERC20(agETH).balanceOf(address(attacker));
        uint256 rsProfit = IERC20(rswETH).balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker agETH", agProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker rswETH", rsProfit, 18);
        assertGt(agProfit, 1_300 ether, "vulnerable PendleStaking should pay the fake reward");
        assertGt(rsProfit, 800 ether, "vulnerable PendleStaking should pay the fake reward");
    }

    /// The patched contract: the same attack reverts inside the harvest; no LP leaves PendleStaking.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Attacker attacker = _setUpAttack();

        uint256 stakingLpA = IERC20(PENDLE_LPT_0x6010).balanceOf(PendleStaking_0x6e79);
        uint256 stakingLpB = IERC20(PENDLE_LPT_0x038c).balanceOf(PendleStaking_0x6e79);
        uint256 vaultAg = IERC20(agETH).balanceOf(balancerVault);
        uint256 vaultRs = IERC20(rswETH).balanceOf(balancerVault);

        vm.expectRevert("ReentrancyGuard: reentrant call");
        attacker.attack();

        emit log_named_decimal_uint("patched: attacker agETH", IERC20(agETH).balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: attacker rswETH", IERC20(rswETH).balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint(
            "patched: PendleStaking agETH-market LP", IERC20(PENDLE_LPT_0x6010).balanceOf(PendleStaking_0x6e79), 18
        );
        emit log_named_decimal_uint(
            "patched: PendleStaking rswETH-market LP", IERC20(PENDLE_LPT_0x038c).balanceOf(PendleStaking_0x6e79), 18
        );
        assertEq(IERC20(agETH).balanceOf(address(attacker)), 0, "attacker must not profit (agETH)");
        assertEq(IERC20(rswETH).balanceOf(address(attacker)), 0, "attacker must not profit (rswETH)");
        assertEq(IERC20(PENDLE_LPT_0x6010).balanceOf(PendleStaking_0x6e79), stakingLpA, "agETH-market LP stays");
        assertEq(IERC20(PENDLE_LPT_0x038c).balanceOf(PendleStaking_0x6e79), stakingLpB, "rswETH-market LP stays");
        assertEq(IERC20(agETH).balanceOf(balancerVault), vaultAg, "flash loan unwound (agETH)");
        assertEq(IERC20(rswETH).balanceOf(balancerVault), vaultRs, "flash loan unwound (rswETH)");
    }

    /// The patch keeps PendleStaking working: a pool whose SY pays a genuine reward is harvested
    /// through both now-guarded entry points, the reward reaches the pool's rewarder and then the
    /// staker, and the lock is released afterwards (deposit + withdraw still work).
    /// (The real agETH/rswETH pools cannot be harvested in this sparse fork dump: their rewarder
    /// slots were never captured and read as address(0), so a fresh honest pool is used.)
    function test_patched_honestHarvestStillWorks() public {
        _applyPatch();
        RewardToken reward = new RewardToken{salt: bytes32(uint256(0xfeed))}(); // CREATE2: see _setUpAttack
        HonestSY sy = new HonestSY{salt: bytes32(uint256(0xc0ffee))}(address(reward));
        address market = sy.createMarketAndStake(); // ~100% of the new pool, like the attacker's setup
        Interfaces.Pool memory pool = Interfaces(PendleStaking_0x6e79).pools(market);
        address keeper = makeAddr("keeper");

        // 1) batchHarvestMarketRewards() (nonReentrant): 100 reward tokens paid by the SY
        reward.mint(address(sy), 100 ether);
        vm.roll(block.number + 1);
        address[] memory markets = new address[](1);
        markets[0] = market;
        vm.prank(keeper);
        Interfaces(PendleStaking_0x6e79).batchHarvestMarketRewards(markets, 0);
        uint256 queued1 = reward.balanceOf(pool.rewarder);
        emit log_named_decimal_uint("patched: rewarder after batchHarvestMarketRewards", queued1, 18);
        assertGt(queued1, 99 ether, "the genuine reward reaches the pool's rewarder");
        assertEq(reward.balanceOf(PendleStaking_0x6e79), 0, "PendleStaking forwards all of it");

        // 2) harvestMarketReward() (nonReentrant): another 50 tokens
        reward.mint(address(sy), 50 ether);
        vm.roll(block.number + 1);
        vm.prank(keeper);
        Interfaces(PendleStaking_0x6e79).harvestMarketReward(market, keeper, 0);
        uint256 queued2 = reward.balanceOf(pool.rewarder) - queued1;
        emit log_named_decimal_uint("patched: rewarder after harvestMarketReward", queued2, 18);
        assertGt(queued2, 49 ether, "second harvest reaches the rewarder too");

        // 3) the staker claims its rewards; the lock is free again for deposit + withdraw
        vm.warp(block.timestamp + 30 days);
        sy.claim(markets);
        emit log_named_decimal_uint("patched: staker claimed", reward.balanceOf(address(sy)), 18);
        assertGt(reward.balanceOf(address(sy)), 0, "staker receives the harvested reward");

        uint256 staked = IERC20(pool.receiptToken).balanceOf(address(sy));
        sy.withdraw(market, staked);
        assertEq(IERC20(pool.receiptToken).balanceOf(address(sy)), 0, "receipt burned on withdraw");
        assertEq(IERC20(market).balanceOf(address(sy)), staked, "LP returned 1:1");
        sy.deposit(market, staked);
        assertEq(IERC20(pool.receiptToken).balanceOf(address(sy)), staked, "deposit mints the receipt again");
    }
}

/// A plain reward token for the honest pool.
contract RewardToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint8 public constant decimals = 18;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// An honest SY: the same minimal SY surface as the PoC's Attacker, but getRewardTokens()
/// names a real reward token and claimRewards() just pays the SY's reward balance to the
/// market. Nothing re-enters PendleStaking. It also acts as the pool's only staker.
contract HonestSY {
    string public name = "";
    string public symbol = "";
    uint8 public immutable decimals = 18;
    mapping(address => uint256) public balanceOf;
    address public immutable rewardToken;
    address public market;

    constructor(address _reward) {
        rewardToken = _reward;
    }

    function transfer(address to, uint256 amount) public returns (bool) {
        balanceOf[to] += amount; // same minimal SY accounting as the PoC's Attacker
        return true;
    }

    function assetInfo() external view returns (uint8, address, uint8) {
        return (0, address(this), 8);
    }

    function exchangeRate() external pure returns (uint256) {
        return 1 ether;
    }

    function getRewardTokens() external view returns (address[] memory tokens) {
        if (msg.sender == market) {
            tokens = new address[](1);
            tokens[0] = rewardToken;
        }
    }

    function rewardIndexesCurrent() external returns (uint256[] memory) {}

    function claimRewards(address) external returns (uint256[] memory amounts) {
        if (msg.sender != market) return amounts;
        amounts = new uint256[](1);
        amounts[0] = RewardToken(rewardToken).balanceOf(address(this));
        if (amounts[0] > 0) RewardToken(rewardToken).transfer(market, amounts[0]);
    }

    /// Same steps as Attacker.createMarket(), for an honest SY.
    function createMarketAndStake() external returns (address) {
        (address PT, address YT) =
            Interfaces(PendleYieldContractFactory).createYieldContract(address(this), 1_735_171_200, true);
        market = Interfaces(PendleMarketFactoryV3).createNewMarket(
            PT, 23_352_202_321_000_000_000, 1_032_480_618_000_000_000, 1_998_002_662_000_000
        );
        Interfaces(PendleMarketRegisterHelper).registerPenpiePool(market);
        balanceOf[YT] += 1 ether;
        Interfaces(YT).mintPY(address(this), address(this));
        IERC20(PT).transfer(market, IERC20(PT).balanceOf(address(this)));
        balanceOf[market] += 1 ether;
        Interfaces(market).mint(address(this), 1 ether, 1 ether);
        IERC20(market).approve(PendleStaking_0x6e79, type(uint256).max);
        Interfaces(PendleMarketDepositHelper_0x1c1f).depositMarket(market, 999_999_999_999_999_000);
        return market;
    }

    function claim(address[] calldata markets) external {
        Interfaces(MasterPenpie).multiclaim(markets);
    }

    function deposit(address _market, uint256 amount) external {
        Interfaces(PendleMarketDepositHelper_0x1c1f).depositMarket(_market, amount);
    }

    function withdraw(address _market, uint256 amount) external {
        Interfaces(PendleMarketDepositHelper_0x1c1f).withdrawMarket(_market, amount);
    }
}
