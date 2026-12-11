// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Farm.withdraw() always
// rejects a withdraw in the same block as the caller's last deposit, the depositTs
// check Sperax shipped in Demeter-Protocol commit e1359d8. Before the patch the check
// sat behind the `sameBlockGuard` flag, which the Exploit sets to false. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa.sol";

// Replays the Exploit's steps against a Farm that already exists, so the reward
// reserve and the snapshots can be inspected after the blocked flash-loan cycle.
contract FlashCycleAttacker is IFlashBorrower {
    Farm public farm;
    MiniToken public farmToken;
    FlashLender public lender;

    constructor(Farm f, MiniToken t, FlashLender l) {
        farm = f;
        farmToken = t;
        lender = l;
    }

    function depositOwn(uint256 amount) external {
        farmToken.approve(address(farm), type(uint256).max);
        farm.deposit(amount);
    }

    function flashCycle(uint256 amount) external {
        lender.flashLoan(amount);
    }

    // Same body as Exploit.onFlashLoan: deposit, same-block withdraw, repay.
    function onFlashLoan(uint256 amount) external {
        farmToken.approve(address(farm), type(uint256).max);
        farm.deposit(amount);
        farm.withdraw(amount);
        farmToken.transfer(address(lender), amount);
    }

    function claim() external returns (uint256) {
        return farm.claim();
    }
}

// Patch verification for finding 59251 (Sperax Farms reward inflation through a flash loan).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa_exp.sol.
//
// Run offline: forge test --offline -vv
contract RewardInflationPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant INIT = 1e18;
    uint256 internal constant FLASH = 1_000_000e18;
    uint256 internal constant RESERVE = 2_000_002e18;

    /// Same attack, patched Farm: the same-block withdraw inside the flash loan reverts,
    /// so the loan cannot be repaid and the whole run (and the inflated snapshot) unwinds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("same-block deposit+withdraw"));
        e.run();

        // The run was rolled back: no reward was claimed and nothing reached the attacker.
        assertEq(e.attackerReward(), 0, "no reward claimed");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(address(e.farm()), address(0), "run rolled back");

        // Same steps against a live patched Farm built exactly as the Exploit builds it
        // (sameBlockGuard = false): the reward reserve and the snapshot stay intact.
        MiniToken farmToken = new MiniToken("Farm", "FARM");
        MiniToken rewardToken = new MiniToken("Reward", "RWD");
        Farm farm = new Farm(farmToken, rewardToken, false);
        FlashLender lender = new FlashLender(farmToken);
        Actor honest = new Actor();
        FlashCycleAttacker attacker = new FlashCycleAttacker(farm, farmToken, lender);

        farmToken.mint(address(lender), FLASH);
        farmToken.mint(address(attacker), INIT);
        farmToken.mint(address(honest), INIT);
        rewardToken.mint(address(farm), RESERVE);

        honest.deposit(farm, farmToken, INIT);
        attacker.depositOwn(INIT);

        vm.expectRevert(bytes("same-block deposit+withdraw"));
        attacker.flashCycle(FLASH);

        assertEq(farm.weight(address(attacker)), INIT, "attacker weight = real stake only");
        assertEq(farmToken.balanceOf(address(lender)), FLASH, "lender keeps its liquidity");
        assertEq(rewardToken.balanceOf(address(farm)), RESERVE, "reward reserve intact");

        // Later, both stakers claim the same fair reward for the same real stake.
        vm.warp(block.timestamp + 1 days);
        assertEq(attacker.claim(), 1e18, "attacker fair reward");
        assertEq(honest.claim(farm), 1e18, "honest fair reward");
        assertEq(rewardToken.balanceOf(address(farm)), RESERVE - 2e18, "only fair rewards paid");
        assertEq(rewardToken.balanceOf(ATTACKER), 0, "nothing at the attacker EOA");

        emit log_named_decimal_uint("attacker weight", farm.weight(address(attacker)), 18);
        emit log_named_decimal_uint("reserve left   ", rewardToken.balanceOf(address(farm)), 18);
    }

    /// An honest staker can still deposit, claim and withdraw once a block has passed;
    /// only a withdraw in the deposit's own block is refused.
    function test_patched_depositWithdrawInLaterBlock() public {
        MiniToken farmToken = new MiniToken("Farm", "FARM");
        MiniToken rewardToken = new MiniToken("Reward", "RWD");
        Farm farm = new Farm(farmToken, rewardToken, false);
        rewardToken.mint(address(farm), 100e18);
        farmToken.mint(address(this), 10e18);
        farmToken.approve(address(farm), type(uint256).max);

        farm.deposit(10e18);
        assertEq(farm.balanceOf(address(this)), 10e18, "staked");
        assertEq(farm.weight(address(this)), 10e18, "weight = stake");

        vm.expectRevert(bytes("same-block deposit+withdraw"));
        farm.withdraw(10e18);

        vm.warp(block.timestamp + 12);
        vm.roll(block.number + 1);
        assertEq(farm.claim(), 10e18, "reward for 10 staked");
        farm.withdraw(4e18);
        assertEq(farm.balanceOf(address(this)), 6e18, "partial withdraw");
        farm.withdraw(6e18);
        assertEq(farm.balanceOf(address(this)), 0, "fully withdrawn");
        assertEq(farmToken.balanceOf(address(this)), 10e18, "stake returned");
        assertEq(rewardToken.balanceOf(address(this)), 10e18, "reward received");

        // A new deposit resets the timer for the next withdraw.
        farm.deposit(1e18);
        vm.expectRevert(bytes("same-block deposit+withdraw"));
        farm.withdraw(1e18);
    }
}
