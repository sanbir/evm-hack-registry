// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for USDTStakingContract28 (July 2023): permissionless tokenAllowAll().
//
// The fix (patch/fix.diff): tokenAllowAll(asset, allowee) gets the contract's existing
// `onlyOwner` modifier. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/BUSD staking.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-07-USDTStakingContract28_exp -vv

interface IUSDT {
    function balanceOf(address) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 value) external; // USDT returns nothing
    function transfer(address to, uint256 value) external; // USDT returns nothing
}

interface IStake {
    function tokenAllowAll(address asset, address allowee) external;
    function deposit(uint256 amount, uint256 lockupPeriod, address referral) external;
    function withdraw(uint256 depositIndex) external;
    function transferAllFunds() external;
    function getDepositInfo(address user)
        external
        view
        returns (uint256[] memory, uint256[] memory, uint256[] memory, uint256[] memory);
}

IUSDT constant USDT = IUSDT(0xdAC17F958D2ee523a2206206994597C13D831ec7);
IStake constant STAKE = IStake(0x800cfD4A2ba8CE93eA2cc814Fce26c3635169017);

/// The DeFiHackLabs attack contract from test/USDTStakingContract28_exp.sol, unchanged in logic.
contract Money {
    function attack() public {
        STAKE.tokenAllowAll(address(USDT), address(this));
        address(USDT).call(
            abi.encodeWithSelector(
                bytes4(0x23b872dd), address(STAKE), address(msg.sender), USDT.balanceOf(address(STAKE))
            )
        );
    }
}

contract USDTStakingContract28PatchTest is Test {
    uint256 constant FORK_BLOCK = 17_696_562;
    uint256 constant POOL = 20_999_916_289; // 20,999.916289 USDT held by the staking contract
    // Etherscan contract creator = the constructor's msg.sender = `_owner`.
    address constant OWNER = 0xdcBeEFB14bA39092711D62cF3ea19aF643F2c155;
    string constant PATCHED_RUNTIME = "patch/runtime/0x800cfd4a2ba8ce93ea2cc814fce26c3635169017.hex";
    string constant NOT_OWNER = "Not the contract owner.";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(address(STAKE), "USDTStakingContract28");
        vm.label(address(USDT), "USDT");
        vm.label(OWNER, "owner");
        // The offline fork state holds only the slots the original PoC touched, so the two
        // constructor-set variables read as zero. Restore their real values:
        // slot 0 = `_owner` (constructor's msg.sender), slot 1 = `_token` (USDT constant).
        vm.store(address(STAKE), bytes32(uint256(0)), bytes32(uint256(uint160(OWNER))));
        vm.store(address(STAKE), bytes32(uint256(1)), bytes32(uint256(uint160(address(USDT)))));
    }

    function _applyPatch() internal {
        vm.etch(address(STAKE), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The fork state already has code at this test contract's first CREATE address (the PoC's
    /// own Money, recorded into anvil_state.json), so a plain `new Money()` hits CreateCollision.
    /// Deploy the same attack contract with CREATE2 and a fixed salt instead.
    function _deployMoney() internal returns (Money) {
        return new Money{salt: bytes32(uint256(0xC0FFEE))}();
    }

    /// Control: on the original code anyone approves themselves and drains the whole pool.
    function test_vulnerable_poolDrained() public {
        assertEq(USDT.balanceOf(address(STAKE)), POOL);
        Money money = _deployMoney();
        money.attack();
        emit log_named_decimal_uint("vulnerable: attacker received (USDT)", USDT.balanceOf(address(this)), 6);
        emit log_named_decimal_uint("vulnerable: staking contract left (USDT)", USDT.balanceOf(address(STAKE)), 6);
        assertEq(USDT.balanceOf(address(this)), POOL, "attacker took the whole pool");
        assertEq(USDT.balanceOf(address(STAKE)), 0, "pool drained");
    }

    /// Patched: the same attack reverts at onlyOwner; no allowance, no transfer.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Money money = _deployMoney();

        vm.expectRevert(bytes(NOT_OWNER));
        money.attack();

        emit log_named_decimal_uint("patched: attacker received (USDT)", USDT.balanceOf(address(this)), 6);
        emit log_named_decimal_uint("patched: staking contract balance (USDT)", USDT.balanceOf(address(STAKE)), 6);
        assertEq(USDT.balanceOf(address(this)), 0, "attacker gets nothing");
        assertEq(USDT.balanceOf(address(STAKE)), POOL, "pool intact");
        assertEq(USDT.allowance(address(STAKE), address(money)), 0, "no allowance was granted");
    }

    /// Patched: the owner can still use tokenAllowAll, and the owner sweep is unchanged.
    function test_patched_ownerCanStillApproveAndSweep() public {
        _applyPatch();
        address spender = makeAddr("spender");

        vm.prank(OWNER);
        STAKE.tokenAllowAll(address(USDT), spender);
        assertEq(USDT.allowance(address(STAKE), spender), type(uint256).max, "owner-granted allowance");

        vm.prank(OWNER);
        STAKE.transferAllFunds();
        assertEq(USDT.balanceOf(OWNER), POOL, "owner sweep still works");
        assertEq(USDT.balanceOf(address(STAKE)), 0);
    }

    /// Patched: a staker can deposit and, after the lockup, withdraw the principal.
    function test_patched_depositAndWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 500e6; // 500 USDT, the minimum of the 7-day tier
        deal(address(USDT), alice, amount);

        vm.startPrank(alice);
        USDT.approve(address(STAKE), amount);
        STAKE.deposit(amount, 7, address(0));
        vm.stopPrank();
        assertEq(USDT.balanceOf(address(STAKE)), POOL + amount, "deposit booked");

        vm.prank(alice);
        vm.expectRevert(bytes("Lockup period not over."));
        STAKE.withdraw(0);

        vm.warp(block.timestamp + 7 days);
        vm.prank(alice);
        STAKE.withdraw(0);
        assertEq(USDT.balanceOf(alice), amount, "principal returned");
        assertEq(USDT.balanceOf(address(STAKE)), POOL, "pool back to its original size");

        // And alice, a non-owner, cannot grant herself an allowance over the pool.
        vm.prank(alice);
        vm.expectRevert(bytes(NOT_OWNER));
        STAKE.tokenAllowAll(address(USDT), alice);
    }
}
