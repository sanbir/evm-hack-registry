// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DaosLocker.collect() no longer
// takes the DAO address as an argument; the DAO is msg.sender, as Shieldify recommended for
// DaosLive H-04. The Exploit sends the same collect(address) calldata as before (it reaches
// the old selector through IDaosLockerV1, because the patched contract no longer has it).
import "../patch/src/test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle.sol";

/// A DAO that collects its own fees, the way the recommendation has DaosLive call the
/// locker: the DAO contract itself is the caller.
contract GenuineDao is IDao {
    address public immutable owner;
    DaosLocker public immutable locker;

    constructor(address owner_, DaosLocker locker_) {
        owner = owner_;
        locker = locker_;
    }

    function token() external pure returns (address) {
        return address(1);
    }

    function lpTokenId() external pure returns (uint256) {
        return 1;
    }

    function collectFees() external {
        require(msg.sender == owner, "not owner");
        locker.collect();
    }
}

// Patch verification for AuditVault finding 57871 (DaosLive H-04, fee theft via arbitrary
// contract impersonation in DaosLocker.collect()). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/57871-h-04-fee-theft-via-arbitrary-contract-impersonation-in-colle_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeTheftPatchTest is Test {
    address constant DAO_OWNER = address(0xDA0);

    /// Same attack, patched locker: collect(address(fake)) hits no function and reverts,
    /// so the fees are not zeroed and nothing is paid to the attacker.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes(""));
        exploit.run();
        assertFalse(exploit.harmed(), "attacker recorded no theft");

        // The same call, step by step, against a patched locker we can inspect.
        DaosLocker locker = new DaosLocker();
        FakeDao fake = new FakeDao(address(exploit));
        vm.prank(address(exploit));
        (bool ok,) = address(locker).call(abi.encodeWithSignature("collect(address)", address(fake)));
        assertFalse(ok, "caller can no longer name the DAO");
        assertEq(locker.fees(), 1000, "fees untouched");
        assertEq(locker.paidTo(), address(0), "nothing paid out");
    }

    /// The DAO itself collects: the fees go to that DAO's owner.
    function test_patched_daoCollectsOwnFees() public {
        DaosLocker locker = new DaosLocker();
        GenuineDao dao = new GenuineDao(DAO_OWNER, locker);

        vm.prank(DAO_OWNER);
        dao.collectFees();

        assertEq(locker.paidTo(), DAO_OWNER, "paid to the DAO's owner");
        assertEq(locker.fees(), 0, "fees collected");
    }

    /// An account that is not a DAO contract cannot collect: owner() on it fails.
    function test_patched_nonDaoCallerCannotCollect() public {
        DaosLocker locker = new DaosLocker();

        vm.prank(address(0xB0B));
        vm.expectRevert();
        locker.collect();

        assertEq(locker.fees(), 1000, "fees untouched");
        assertEq(locker.paidTo(), address(0), "nothing paid out");
    }
}
