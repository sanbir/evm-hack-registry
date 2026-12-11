// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";

// Patch verification for the DAO Maker SHO vesting drain (Sept 2021).
//
// The vesting clone 0x2FD6...5940 is an EIP-1167 proxy that delegatecalls the shared
// implementation 0xF17C...8eE2. The implementation has no verified source, so the fix is
// a bytecode patch of its runtime (patch/bytecode-patch.py -> patch/runtime/<impl>.hex),
// equivalent to adding as the first line of init():
//
//     require(!hasInitialized, "Vesting: already initialized");
//
// init() already sets `hasInitialized` (slot 6, byte 0) but never checked it. The test
// etches the patched runtime over the implementation, so every clone that delegates to
// it is fixed at once.
//
// Run offline: _shared/run_poc.sh 2021-09-DaoMaker_exp --match-path test/DaoMaker_patch.sol -vv

interface IVesting {
    function init(uint256, uint256[] calldata, uint256[] calldata, address) external;
    function emergencyExit(address) external;
    function owner() external view returns (address);
    function hasInitialized() external view returns (bool);
    function token() external view returns (address);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

address constant CLONE = 0x2FD602Ed1F8cb6DEaBA9BEDd560ffE772eb85940;
address constant IMPL = 0xF17CA0E0F24A5FA27944275Fa0ceDec24Fbf8eE2;
address constant DERC = 0x9fa69536d1cda4A04cFB50688294de75B505a9aE;
address constant DAO_MAKER_OWNER = 0x95626473b6782292D20f1b07a85a8B7F6aB63677;

/// The attack from test/DaoMaker_exp.sol (ContractTest.testExploit), moved into its own
/// contract so it can run against both versions.
contract DaoMakerAttacker {
    function run() external {
        uint256[] memory releasePeriods = new uint256[](1);
        releasePeriods[0] = 5_702_400;
        uint256[] memory releasePercents = new uint256[](1);
        releasePercents[0] = 10_000;
        // initialize to become contract owner
        IVesting(CLONE).init(1_640_984_401, releasePeriods, releasePercents, DERC);
        // call emergencyExit to drain out the token.
        IVesting(CLONE).emergencyExit(address(this));
    }
}

contract DaoMakerPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xf17ca0e0f24a5fa27944275fa0cedec24fbf8ee2.hex";
    uint256 constant CLONE_DERC = 5_760_000 ether;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 13_155_320);
        vm.label(CLONE, "DERC vesting clone");
        vm.label(IMPL, "Vesting implementation");
        vm.label(DERC, "DERC");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _schedule() internal pure returns (uint256[] memory periods, uint256[] memory percents) {
        periods = new uint256[](2);
        periods[0] = 30 days;
        periods[1] = 30 days;
        percents = new uint256[](2);
        percents[0] = 5_000;
        percents[1] = 5_000;
    }

    /// A fresh EIP-1167 clone of the (patched) implementation, as DAO Maker deploys one per sale.
    function _newClone() internal returns (address clone) {
        bytes memory creation = abi.encodePacked(
            hex"3d602d80600a3d3981f3363d3d373d3d3d363d73", IMPL, hex"5af43d82803e903d91602b57fd5bf3"
        );
        assembly {
            clone := create(0, add(creation, 0x20), mload(creation))
        }
        require(clone != address(0), "clone deploy failed");
    }

    /// Control: on the original implementation anyone re-runs init(), becomes owner and sweeps the clone.
    function test_vulnerable_reinitDrainsClone() public {
        assertEq(IVesting(CLONE).owner(), DAO_MAKER_OWNER);
        assertTrue(IVesting(CLONE).hasInitialized(), "clone was already initialized");
        assertEq(IERC20Min(DERC).balanceOf(CLONE), CLONE_DERC);

        DaoMakerAttacker attacker = new DaoMakerAttacker();
        attacker.run();

        emit log_named_decimal_uint("vulnerable: attacker DERC", IERC20Min(DERC).balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: clone DERC", IERC20Min(DERC).balanceOf(CLONE), 18);
        assertEq(IVesting(CLONE).owner(), address(attacker), "attacker became owner");
        assertEq(IERC20Min(DERC).balanceOf(address(attacker)), CLONE_DERC, "clone swept");
        assertEq(IERC20Min(DERC).balanceOf(CLONE), 0);
    }

    /// Patched: the same attack reverts at init(); owner and the 5.76M DERC stay put.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        DaoMakerAttacker attacker = new DaoMakerAttacker();

        vm.expectRevert(bytes("Vesting: already initialized"));
        attacker.run();

        // Even calling emergencyExit directly fails: ownership was never taken.
        vm.prank(address(attacker));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        IVesting(CLONE).emergencyExit(address(attacker));

        emit log_named_decimal_uint("patched: attacker DERC", IERC20Min(DERC).balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: clone DERC", IERC20Min(DERC).balanceOf(CLONE), 18);
        assertEq(IVesting(CLONE).owner(), DAO_MAKER_OWNER, "owner unchanged");
        assertEq(IERC20Min(DERC).balanceOf(CLONE), CLONE_DERC, "clone keeps its DERC");
        assertEq(IERC20Min(DERC).balanceOf(address(attacker)), 0, "attacker gets nothing");
    }

    /// Patched: a new clone is initialized exactly once, by whoever sets it up, and stays theirs.
    function test_patched_freshCloneInitializesOnce() public {
        _applyPatch();
        address clone = _newClone();
        (uint256[] memory periods, uint256[] memory percents) = _schedule();
        address operator = makeAddr("daoMakerOperator");
        address mallory = makeAddr("mallory");

        assertFalse(IVesting(clone).hasInitialized());
        vm.prank(operator);
        IVesting(clone).init(block.timestamp + 1 days, periods, percents, DERC);
        assertTrue(IVesting(clone).hasInitialized(), "first init works");
        assertEq(IVesting(clone).owner(), operator);
        assertEq(IVesting(clone).token(), DERC);

        vm.prank(mallory);
        vm.expectRevert(bytes("Vesting: already initialized"));
        IVesting(clone).init(block.timestamp + 1 days, periods, percents, DERC);
        assertEq(IVesting(clone).owner(), operator, "second init cannot take ownership");
    }

    /// Patched: the legitimate owner's emergency exit still works on the live clone.
    function test_patched_ownerEmergencyExitStillWorks() public {
        _applyPatch();
        address treasury = makeAddr("treasury");
        vm.prank(DAO_MAKER_OWNER);
        IVesting(CLONE).emergencyExit(treasury);
        assertEq(IERC20Min(DERC).balanceOf(treasury), CLONE_DERC, "owner rescue moves the full balance");
        assertEq(IERC20Min(DERC).balanceOf(CLONE), 0);
    }
}
