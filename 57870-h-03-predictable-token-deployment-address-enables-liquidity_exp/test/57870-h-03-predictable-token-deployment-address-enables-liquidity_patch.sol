// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DaosLive.finalize takes a salt
// chosen by the owner and deploys the token with CREATE2, as Shieldify recommended for H-03.
// The Exploit sends the same no-salt finalize() calldata as before (through IDaosLiveV1,
// because the patched contract no longer declares it).
import "../patch/src/test/57870-h-03-predictable-token-deployment-address-enables-liquidity.sol";

// Patch verification for finding 57870 (predictable token deployment address in finalize()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57870-h-03-predictable-token-deployment-address-enables-liquidity_exp.sol.
//
// Run offline: forge test --offline -vv
contract PredictableTokenAddressPatchTest is Test {
    /// Same attack, patched DaosLive: the no-salt finalize() the attacker relies on is gone,
    /// so run() reverts and no token address is ever produced for the precomputed one.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes(""));
        exploit.run();

        assertFalse(exploit.harmed(), "attacker did not get a predictable token address");
        assertFalse(exploit.seeded(), "the pre-seeding step was rolled back");
    }

    /// The owner finalizes with a salt only it knows. The token is deployed at the CREATE2
    /// address for that salt, not at any address derivable from the deployer and a nonce.
    function test_patched_ownerFinalizeDeploysTokenAtSaltedAddress() public {
        DaosLive live = new DaosLive();
        assertEq(live.owner(), address(this), "deployer is owner");
        bytes32 salt = keccak256("owner secret chosen at finalize time");

        address expected = vm.computeCreate2Address(salt, keccak256(type(DaosToken).creationCode), address(live));
        // What an attacker can precompute without the salt: the next CREATE address of DaosLive,
        // or the reduction's old formula.
        address createPrediction = vm.computeCreateAddress(address(live), vm.getNonce(address(live)));
        address oldPrediction =
            address(uint160(uint256(keccak256(abi.encodePacked(address(this), uint256(1))))));

        address deployed = live.finalize(salt);

        assertEq(deployed, expected, "token at the CREATE2 address for the owner's salt");
        assertEq(live.token(), deployed, "token recorded");
        assertGt(deployed.code.length, 0, "token contract deployed");
        assertTrue(deployed != createPrediction, "not the nonce-based CREATE address");
        assertTrue(deployed != oldPrediction, "not the old predictable address");
    }

    /// The salt stays the owner's: an outside caller cannot finalize with a salt it chose
    /// (that would let it precompute the address again).
    function test_patched_nonOwnerCannotPickSalt() public {
        DaosLive live = new DaosLive();
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("not owner"));
        live.finalize(bytes32(uint256(1)));
        assertEq(live.token(), address(0), "no token deployed");
    }
}
