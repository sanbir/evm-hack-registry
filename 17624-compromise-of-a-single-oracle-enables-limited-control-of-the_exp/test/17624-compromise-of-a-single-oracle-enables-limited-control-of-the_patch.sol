// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy of the flattened API3 server (patch/fix.diff): aggregateBeacons
// publishes an odd-length median only when at least two beacons reported it.
// The Exploit and its run() are otherwise the playground attack unchanged.
import "../patch/src/test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the.sol";

// Patch verification for finding 17624 (one compromised Airnode names the dAPI median).
// The control (598 becomes 601 on the original server) is the PoC's own test,
// test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the_exp.sol.
//
// Run: _shared/run_poc.sh 17624-compromise-of-a-single-oracle-enables-limited-control-of-the_exp -vv
contract Finding17624PatchTest is Test {
    uint256 private constant PK0 = 0x101;
    uint256 private constant PK1 = 0x202;
    uint256 private constant PK2 = 0x303;
    bytes32 private constant T0 = bytes32(uint256(0x10));
    bytes32 private constant T1 = bytes32(uint256(0x11));
    bytes32 private constant T2 = bytes32(uint256(0x12));
    uint256 private constant TS = 1700000000;

    function _quorumRevert() private pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", "Median lacks quorum");
    }

    function _update(
        BeaconSetHarness server,
        uint256 privateKey,
        bytes32 templateId,
        uint256 timestamp,
        int256 value
    ) private {
        bytes memory data = abi.encode(value);
        bytes32 unsignedHash = keccak256(abi.encodePacked(templateId, timestamp, data));
        bytes32 signedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", unsignedHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, signedHash);
        server.updateBeaconWithSignedData(
            vm.addr(privateKey),
            templateId,
            timestamp,
            data,
            abi.encodePacked(r, s, v)
        );
    }

    function _ids(BeaconSetHarness server) private returns (bytes32[] memory ids) {
        ids = new bytes32[](3);
        ids[0] = server.beaconId(vm.addr(PK0), T0);
        ids[1] = server.beaconId(vm.addr(PK1), T1);
        ids[2] = server.beaconId(vm.addr(PK2), T2);
    }

    /// Same reports as Exploit.run(). The playground call reverts, and the beacon
    /// set that already stored 598 is left there when the 601 aggregation reverts.
    function test_patched_exploitBlocked() public {
        vm.warp(TS);

        Exploit exploit = new Exploit();
        vm.expectRevert(_quorumRevert());
        exploit.run();

        BeaconSetHarness server = new BeaconSetHarness();
        _update(server, PK0, T0, TS, 603);
        _update(server, PK1, T1, TS, 598);
        _update(server, PK2, T2, TS, 598);
        bytes32[] memory ids = _ids(server);
        bytes32 setId = server.updateBeaconSetWithBeacons(ids);
        (int224 baseline, uint32 baselineTs) = server.read(setId);
        assertEq(baseline, 598, "baseline median");
        assertEq(uint256(baselineTs), TS, "baseline timestamp");

        _update(server, PK2, T2, TS + 1, 601);
        (int224 compromisedBeacon,) = server.read(ids[2]);
        assertEq(compromisedBeacon, 601, "compromised beacon was stored");

        vm.expectRevert(_quorumRevert());
        server.updateBeaconSetWithBeacons(ids);

        (int224 kept,) = server.read(setId);
        (int224 honest0,) = server.read(ids[0]);
        (int224 honest1,) = server.read(ids[1]);
        assertEq(kept, 598, "set median unchanged");
        assertEq(honest0, 603, "honest 603 untouched");
        assertEq(honest1, 598, "honest 598 untouched");
        console2.log("patched beacon-set median");
        console2.log(uint256(int256(kept)));
    }

    /// Two beacons agreeing still move the set, and an even set of distinct
    /// reports still returns the original average.
    function test_patched_agreedUpdatesStillAggregate() public {
        vm.warp(TS);
        BeaconSetHarness server = new BeaconSetHarness();
        _update(server, PK0, T0, TS, 603);
        _update(server, PK1, T1, TS, 598);
        _update(server, PK2, T2, TS, 598);
        bytes32[] memory ids = _ids(server);
        bytes32 setId = server.updateBeaconSetWithBeacons(ids);
        (int224 baseline,) = server.read(setId);
        assertEq(baseline, 598, "two reports of 598 publish 598");

        // The two low reporters both move to 610. 610 is shared, so the set follows.
        _update(server, PK1, T1, TS + 1, 610);
        _update(server, PK2, T2, TS + 1, 610);
        server.updateBeaconSetWithBeacons(ids);
        (int224 moved, uint32 movedTs) = server.read(setId);
        assertEq(moved, 610, "quorum median 610");
        assertEq(uint256(movedTs), TS + 1, "median timestamp follows the two updates");
        (int224 stale,) = server.read(ids[0]);
        assertEq(stale, 603, "the beacon that did not update stays 603");

        // Even length is unchanged: average(500, 700) = 600, no agreement required.
        BeaconSetHarness pairServer = new BeaconSetHarness();
        _update(pairServer, PK0, T0, TS, 500);
        _update(pairServer, PK1, T1, TS, 700);
        bytes32[] memory pair = new bytes32[](2);
        pair[0] = pairServer.beaconId(vm.addr(PK0), T0);
        pair[1] = pairServer.beaconId(vm.addr(PK1), T1);
        bytes32 pairId = pairServer.updateBeaconSetWithBeacons(pair);
        (int224 avg,) = pairServer.read(pairId);
        assertEq(avg, 600, "even-set average");

        console2.log("agreed median");
        console2.log(uint256(int256(moved)));
        console2.log("even average");
        console2.log(uint256(int256(avg)));
    }
}
