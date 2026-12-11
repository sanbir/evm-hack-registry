// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): a stake that lasts at
// most one epoch contributes its total `computationUnits` to
// computationUnitsAvailable instead of `computationUnits * epochLength / duration`,
// the cap Subsquid shipped in commit b4e0dab. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/31547-h-02-computationunitsavailable-can-overestimate-number-of-av.sol";

// Patch verification for finding 31547 (Subsquid H-02).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31547-h-02-computationunitsavailable-can-overestimate-number-of-av_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31547PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant EPOCH_LENGTH = 5;
    bytes internal constant PEER = hex"01";

    function _registry() internal returns (MiniToken token, GatewayRegistry registry) {
        token = new MiniToken();
        registry = new GatewayRegistry(token, EPOCH_LENGTH);
        token.mint(address(this), 1_000 ether);
        token.approve(address(registry), type(uint256).max);
    }

    /// Same attack, patched registry: the 1-block stake reports only the 10 units it
    /// was granted, so the Exploit's own `available == 50` check reverts and no
    /// over-allocation is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CUMarker marker = e.marker();

        vm.expectRevert(bytes("available mismatch"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no over-allocation recorded at SINK");
        assertEq(marker.totalSupply(), 0, "no CU marker minted");

        // The same stake, replayed step by step without the Exploit's assertions:
        // 10 SQD locked for 1 block (< epochLength 5) is granted 10 units and the
        // patched view reports exactly 10 available (was 50).
        (MiniToken token, GatewayRegistry registry) = _registry();
        registry.stake(PEER, 10 ether, 1);
        uint256 granted = registry.getStakes(PEER)[0].computationUnits;
        uint256 available = registry.computationUnitsAvailable(PEER);
        emit log_named_uint("granted (total units paid for)", granted);
        emit log_named_uint("available (patched)", available);
        assertEq(granted, 10, "granted 10 units");
        assertEq(available, 10, "available capped at the units granted");
        assertLe(available, granted, "availability never exceeds the total granted");
        assertEq(token.balanceOf(address(registry)), 10 ether, "stake still taken");
    }

    /// Stakes longer than one epoch keep the original per-epoch share, a stake of
    /// exactly one epoch gets its full grant, several active stakes still add up,
    /// and an expired stake contributes nothing.
    function test_patched_perEpochShareStillWorks() public {
        (, GatewayRegistry registry) = _registry();

        // 100 SQD for 20 blocks: 2000 units over 4 epochs -> 500 per epoch (unchanged).
        registry.stake(PEER, 100 ether, 20);
        assertEq(registry.getStakes(PEER)[0].computationUnits, 2_000, "long stake granted 2000");
        assertEq(registry.computationUnitsAvailable(PEER), 500, "long stake: 2000 * 5 / 20");

        // 10 SQD for exactly one epoch: 50 units, all usable in that epoch (unchanged).
        bytes memory peer2 = hex"02";
        registry.stake(peer2, 10 ether, EPOCH_LENGTH);
        assertEq(registry.computationUnitsAvailable(peer2), 50, "one-epoch stake: full grant");

        // A short stake on top of the long one adds its own 10 units, not 50.
        registry.stake(PEER, 10 ether, 1);
        assertEq(registry.computationUnitsAvailable(PEER), 510, "500 + 10");

        // After the short stake's 1-block window only the long stake counts; after
        // the long stake ends nothing is available.
        vm.roll(block.number + 1);
        assertEq(registry.computationUnitsAvailable(PEER), 500, "short stake expired");
        vm.roll(block.number + 20);
        assertEq(registry.computationUnitsAvailable(PEER), 0, "all stakes expired");
    }
}
