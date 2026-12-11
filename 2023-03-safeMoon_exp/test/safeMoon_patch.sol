// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";

// Patch verification for the SafeMoon mint/burn access-control bugs (March 2023).
//
// The fix (patch/fix.diff) follows SafeMoon's later implementation behind the same proxy
// (0xa35aae8d…): `onlyWhitelistMint` requires the caller to BE whitelisted (the vulnerable
// code had the check inverted, `!whitelistMint[msg.sender]`), and `burn` is gated by that
// modifier and burns only `msg.sender`'s own tokens (`burn(uint256)` instead of
// `burn(address from, uint256)`). The patched runtime in patch/runtime/<address>.hex is
// the patched Safemoon source compiled with the on-chain implementation's exact settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode. The proxy delegatecalls into that implementation.
//
// Run offline: _shared/run_poc.sh 2023-03-safeMoon_exp --match-path test/safeMoon_patch.sol -vv

interface ISafemoonP {
    function bridgeBurnAddress() external view returns (address);
    function uniswapV2Pair() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function owner() external view returns (address);
    function whitelistMint(address account) external view returns (bool);
    function setWhitelistMint(address wl) external;
    function mint(address user, uint256 amount) external;
}

interface IBurnAnyAccount {
    function burn(address from, uint256 amount) external; // vulnerable signature
}

interface IBurnOwn {
    function burn(uint256 amount) external; // patched signature (SafeMoon's fix)
}

ISafemoonP constant SFM = ISafemoonP(0x42981d0bfbAf196529376EE702F2a9Eb9092fcB5); // proxy
address constant IMPL = 0x8e7877FE58bc2A979692862DF9E84E1BF7EC94Ae; // Safemoon implementation

/// The attack the Playground runs (scripts/poc-configs/synthetic/safeMoon.sol, a copy of
/// testMint()'s body): mint bridgeBurnAddress's whole balance to itself.
contract SafeMoonMintDrain {
    function run() external {
        address bridgeBurn = SFM.bridgeBurnAddress();
        uint256 drainable = SFM.balanceOf(bridgeBurn);
        SFM.mint(address(this), drainable);
    }
}

contract SafemoonPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x8e7877fe58bc2a979692862df9e84e1bf7ec94ae.hex";
    uint256 constant DRAINED = 81_804_509_291_616_467_966; // bridgeBurnAddress balance at the fork block

    address bridge;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 26_854_757);
        bridge = SFM.bridgeBurnAddress();
        vm.label(address(SFM), "SafeMoon (proxy)");
        vm.label(IMPL, "SafeMoon (implementation)");
        vm.label(bridge, "bridgeBurnAddress");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control (original code): anyone mints bridgeBurnAddress's whole balance to itself.
    function test_vulnerable_mintDrainsBridgeBurnAddress() public {
        SafeMoonMintDrain attack = new SafeMoonMintDrain();
        attack.run();
        emit log_named_uint("vulnerable: exploit SFM", SFM.balanceOf(address(attack)));
        emit log_named_uint("vulnerable: bridgeBurnAddress SFM after", SFM.balanceOf(bridge));
        assertEq(SFM.balanceOf(address(attack)), DRAINED, "exploit took the whole bridge balance");
        assertEq(SFM.balanceOf(bridge), 0, "bridgeBurnAddress drained");
    }

    /// Control (original code): anyone burns another account's SFM (the testBurn primitive
    /// used on the AMM pair). `uniswapV2Pair()`'s SFM balance reads 0 in this PoC's state dump
    /// (block 26,854,757), so a victim is funded here through the open mint instead.
    function test_vulnerable_burnFromAnyAccount() public {
        address victim = makeAddr("victim"); // stands in for the SFM/WBNB pair
        uint256 amount = 1_000 * 1e9; // 1,000 SFM
        SFM.mint(victim, amount);
        assertEq(SFM.balanceOf(victim), amount);

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        IBurnAnyAccount(address(SFM)).burn(victim, amount - 1_000_000_000);
        emit log_named_uint("vulnerable: victim SFM before", amount);
        emit log_named_uint("vulnerable: victim SFM after", SFM.balanceOf(victim));
        assertEq(SFM.balanceOf(victim), 1_000_000_000, "victim burned down to 1e9 wei by a stranger");
    }

    /// The patched implementation: the same attack reverts and bridgeBurnAddress keeps its SFM.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 bridgeBefore = SFM.balanceOf(bridge);
        assertEq(bridgeBefore, DRAINED);
        SafeMoonMintDrain attack = new SafeMoonMintDrain();
        vm.expectRevert(bytes("Invalid"));
        attack.run();
        emit log_named_uint("patched: exploit SFM", SFM.balanceOf(address(attack)));
        emit log_named_uint("patched: bridgeBurnAddress SFM", SFM.balanceOf(bridge));
        assertEq(SFM.balanceOf(address(attack)), 0, "exploit gets nothing");
        assertEq(SFM.balanceOf(bridge), bridgeBefore, "bridgeBurnAddress keeps its balance");
    }

    /// The patched implementation: nobody can burn another account's SFM any more.
    function test_patched_burnFromAnyAccountBlocked() public {
        _applyPatch();
        address victim = makeAddr("victim"); // stands in for the SFM/WBNB pair
        uint256 amount = 1_000 * 1e9;
        vm.prank(SFM.owner());
        SFM.setWhitelistMint(address(this));
        SFM.mint(victim, amount); // honest bridge mint
        assertEq(SFM.balanceOf(victim), amount);

        address stranger = makeAddr("stranger");
        // The old any-account selector no longer exists.
        vm.prank(stranger);
        vm.expectRevert();
        IBurnAnyAccount(address(SFM)).burn(victim, amount - 1_000_000_000);

        // The new burn(uint256) is whitelist-only and only burns the caller's own tokens.
        vm.prank(stranger);
        vm.expectRevert(bytes("Invalid"));
        IBurnOwn(address(SFM)).burn(1);

        assertEq(SFM.balanceOf(victim), amount, "victim SFM untouched");
    }

    /// The patch keeps the bridge working: a whitelisted bridge account can still mint out of
    /// bridgeBurnAddress and burn its own SFM back into it.
    function test_patched_whitelistedMintAndBurnWork() public {
        _applyPatch();
        address minter = makeAddr("bridgeMinter");
        address user = makeAddr("user");
        uint256 amount = 1_000 * 1e9; // 1,000 SFM

        vm.prank(minter);
        vm.expectRevert(bytes("Invalid"));
        SFM.mint(user, amount); // not whitelisted yet

        vm.prank(SFM.owner());
        SFM.setWhitelistMint(minter);
        assertTrue(SFM.whitelistMint(minter));

        uint256 bridgeBefore = SFM.balanceOf(bridge);
        vm.prank(minter);
        SFM.mint(user, amount);
        assertEq(SFM.balanceOf(user), amount, "user received the minted SFM");
        assertEq(SFM.balanceOf(bridge), bridgeBefore - amount, "taken from bridgeBurnAddress");

        vm.prank(minter);
        SFM.mint(minter, amount);
        vm.prank(minter);
        IBurnOwn(address(SFM)).burn(amount);
        assertEq(SFM.balanceOf(minter), 0, "minter burned its own SFM");
        assertEq(SFM.balanceOf(bridge), bridgeBefore - amount, "burned SFM went back to bridgeBurnAddress");
        assertEq(SFM.balanceOf(user), amount, "other holders untouched");
    }
}
