// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Nova Exchange owner-mint rug (BSC, Dec 2022).
//
// The fix (patch/fix.diff): rewardHolders() requires
// `_totalSupply + amount <= _MAX_SUPPLY`, where _MAX_SUPPLY is a new constant equal to
// the 100,000,000 NOVA the constructor mints. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/Nova.sol) compiled with
// the on-chain contract's exact compiler settings (v0.8.9, optimizer off); it is built
// by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2022-12-NovaExchange_exp --match-path test/NovaExchange_patch.sol -vv

interface INova {
    function rewardHolders(uint256 amount) external;
    function burn(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function owner() external view returns (address);
}

contract NovaExchangePatchTest is Test {
    INova constant NOVA = INova(0xB5B27564D05Db32CF4F25813D35b6E6de9210941);
    address constant OWNER = 0xCBF184b8156e1271449CFb42A7D0556A8DCFEf72; // the attacker is the owner
    uint256 constant MINT = 10_000_000_000_000_000_000_000_000_000; // 1e28 raw = 1e19 NOVA (9 decimals)
    uint256 constant MAX_SUPPLY = 100_000_000 * 1e9; // the constructor's fixed supply
    string constant PATCHED_RUNTIME = "patch/runtime/0xb5b27564d05db32cf4f25813d35b6e6de9210941.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 23_749_678);
        vm.label(address(NOVA), "Nova");
        vm.label(OWNER, "Owner/Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(NOVA), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the owner mints 1e28 raw NOVA to itself from nothing.
    function test_vulnerable_ownerMintsFromNothing() public {
        assertEq(NOVA.owner(), OWNER);
        uint256 balBefore = NOVA.balanceOf(OWNER);
        uint256 supplyBefore = NOVA.totalSupply();
        vm.prank(OWNER);
        NOVA.rewardHolders(MINT);
        emit log_named_decimal_uint("vulnerable: owner NOVA before", balBefore, 9);
        emit log_named_decimal_uint("vulnerable: owner NOVA after ", NOVA.balanceOf(OWNER), 9);
        emit log_named_decimal_uint("vulnerable: totalSupply after", NOVA.totalSupply(), 9);
        assertEq(NOVA.balanceOf(OWNER), balBefore + MINT, "owner minted 1e28 raw NOVA");
        assertEq(NOVA.totalSupply(), supplyBefore + MINT, "supply inflated by 1e28 raw NOVA");
    }

    /// The patched contract: the same call reverts at the supply cap and nothing is minted.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 balBefore = NOVA.balanceOf(OWNER);
        uint256 supplyBefore = NOVA.totalSupply();
        vm.prank(OWNER);
        vm.expectRevert(bytes("Nova: max supply exceeded"));
        NOVA.rewardHolders(MINT);
        emit log_named_decimal_uint("patched: owner NOVA after ", NOVA.balanceOf(OWNER), 9);
        emit log_named_decimal_uint("patched: totalSupply after", NOVA.totalSupply(), 9);
        assertEq(NOVA.balanceOf(OWNER), balBefore, "owner balance unchanged");
        assertEq(NOVA.totalSupply(), supplyBefore, "totalSupply unchanged");
    }

    /// The patch keeps the owner's supply controls working inside the fixed supply:
    /// burn still works, a mint that stays within 100M NOVA succeeds (exactly up to the
    /// cap), one raw unit more reverts, and non-owners are still rejected.
    function test_patched_mintWithinCapStillWorks() public {
        _applyPatch();

        // Burn the owner's holdings down so total supply is 90M NOVA (other holders keep
        // their 80M NOVA; the owner keeps 10M).
        uint256 burnAmount = NOVA.totalSupply() - 90_000_000 * 1e9;
        uint256 balBefore = NOVA.balanceOf(OWNER);
        vm.prank(OWNER);
        NOVA.burn(burnAmount);
        assertEq(NOVA.totalSupply(), 90_000_000 * 1e9, "supply burned down to 90M");
        assertEq(NOVA.balanceOf(OWNER), balBefore - burnAmount, "burn debits the owner");

        // Mint 5M: allowed, credited to the owner.
        uint256 bal = NOVA.balanceOf(OWNER);
        vm.prank(OWNER);
        NOVA.rewardHolders(5_000_000 * 1e9);
        assertEq(NOVA.totalSupply(), 95_000_000 * 1e9);
        assertEq(NOVA.balanceOf(OWNER), bal + 5_000_000 * 1e9);

        // Mint exactly up to the cap: allowed.
        vm.prank(OWNER);
        NOVA.rewardHolders(5_000_000 * 1e9);
        assertEq(NOVA.totalSupply(), MAX_SUPPLY, "supply at the cap");
        emit log_named_decimal_uint("patched: totalSupply at cap", NOVA.totalSupply(), 9);

        // One raw unit past the cap: rejected.
        vm.prank(OWNER);
        vm.expectRevert(bytes("Nova: max supply exceeded"));
        NOVA.rewardHolders(1);

        // Access control is unchanged.
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        NOVA.rewardHolders(1);
    }
}
