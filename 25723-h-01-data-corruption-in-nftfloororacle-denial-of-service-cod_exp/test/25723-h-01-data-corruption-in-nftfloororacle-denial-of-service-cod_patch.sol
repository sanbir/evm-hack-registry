// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _removeFeeder requires the
// stored index to match and writes feederPositionMap[lastFeeder].index before pop,
// the body ParaSpace shipped in paraspace-core 780ff794. Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod.sol";

// Patch verification for finding 25723 (NFTFloorOracle feeder index not updated).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/25723-h-01-data-corruption-in-nftfloororacle-denial-of-service-cod_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract NFTFloorOraclePatchTest is Test {
    address internal constant feederA = 0x5B38Da6a701c568545dCfcB03FcB875f56beddC4;
    address internal constant feederB = 0xAb8483F64d9C6d1EcF9b849Ae677dD3315835cb2;
    address internal constant feederC = 0x4B20993Bc481177ec7E8f571ceCaE8A9e22C02db;

    /// Same attack, patched oracle: removing B stores C at index 1, so the exploit's
    /// require that C is still at 2 reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NFTFloorOracle oracle = e.oracle();
        assertEq(oracle.feederCount(), 0, "setup: empty list");

        vm.expectRevert(bytes("C map not updated"));
        e.run();

        assertEq(oracle.feederCount(), 0, "list rolled back");
        (bool regA,) = oracle.feederPositionMap(feederA);
        (bool regB,) = oracle.feederPositionMap(feederB);
        (bool regC, uint8 idxC) = oracle.feederPositionMap(feederC);
        assertFalse(regA, "A not registered");
        assertFalse(regB, "B not registered");
        assertFalse(regC, "C not stuck registered");
        assertEq(idxC, 0, "C index cleared");
        assertFalse(e.mapCorrupted(), "corruption flag not committed");
        assertFalse(e.removeCReverted(), "OOB removal was not reached");
    }

    /// Honest add and remove: a middle removal updates the moved feeder, that feeder
    /// can then be removed, and removing the first of two writes the survivor to index 0.
    function test_patched_removalsKeepFeederIndices() public {
        NFTFloorOracle oracle = new NFTFloorOracle();
        address[] memory list = new address[](3);
        list[0] = feederA;
        list[1] = feederB;
        list[2] = feederC;
        oracle.addFeeders(list);

        assertEq(oracle.feederCount(), 3, "three feeders");
        assertEq(oracle.feeders(0), feederA, "A at 0");
        assertEq(oracle.feeders(1), feederB, "B at 1");
        assertEq(oracle.feeders(2), feederC, "C at 2");
        assertEq(oracle.indexOf(feederA), 0, "map A");
        assertEq(oracle.indexOf(feederB), 1, "map B");
        assertEq(oracle.indexOf(feederC), 2, "map C");

        oracle.removeFeeder(feederB);
        assertEq(oracle.feederCount(), 2, "B removed");
        assertEq(oracle.feeders(0), feederA, "A stays at 0");
        assertEq(oracle.feeders(1), feederC, "C moved to 1");
        assertEq(oracle.indexOf(feederA), 0, "A index unchanged");
        assertEq(oracle.indexOf(feederC), 1, "C index updated");
        (bool regB,) = oracle.feederPositionMap(feederB);
        assertFalse(regB, "B unregistered");

        oracle.removeFeeder(feederC);
        assertEq(oracle.feederCount(), 1, "moved feeder removed");
        assertEq(oracle.feeders(0), feederA, "A remains");
        assertEq(oracle.indexOf(feederA), 0, "A still at 0");
        (bool regC,) = oracle.feederPositionMap(feederC);
        assertFalse(regC, "C unregistered");

        oracle.removeFeeder(feederA);
        assertEq(oracle.feederCount(), 0, "last feeder removed");
        (bool regA,) = oracle.feederPositionMap(feederA);
        assertFalse(regA, "A unregistered");

        oracle.addFeeder(feederA);
        oracle.addFeeder(feederB);
        assertEq(oracle.indexOf(feederA), 0, "re-added A at 0");
        assertEq(oracle.indexOf(feederB), 1, "re-added B at 1");
        oracle.removeFeeder(feederA);
        assertEq(oracle.feederCount(), 1, "first of two removed");
        assertEq(oracle.feeders(0), feederB, "B moved to 0");
        assertEq(oracle.indexOf(feederB), 0, "B index updated to 0");

        vm.expectRevert(bytes("not exist"));
        oracle.removeFeeder(feederC);
        vm.expectRevert(bytes("exists"));
        oracle.addFeeder(feederB);
    }
}
