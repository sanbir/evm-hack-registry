// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.0 <0.9.0;

import "forge-std/Test.sol";

// Patch verification for The Sandbox LAND `_burn` flaw (Ethereum, 2022).
//
// The fix (patch/fix.diff): `ERC721BaseToken._burn(address from, address owner, uint256 id)` is
// `internal` instead of `public`, the one-word change The Sandbox made in commit 4239515 and shipped
// in the new LAND contract (0x5CC5B05a8A13E3fBDB0BB9FcCd98D38e50F90c38, first implementation
// 0x1fc6479bdc7511c6803aff2f477e0fd3171606e0). The patched runtime in patch/runtime/<address>.hex is
// patch/src/src/Land/erc721/ERC721BaseToken.sol compiled with the on-chain Land settings (solc 0.5.9,
// optimizer 2000 runs) by crypto-training's scripts/build-poc-patch.mjs: the same code the EVM
// Playground runs in "Patched" mode, etched over Land at the PoC's fork block.
//
// The fork state (anvil_state.json) holds only the storage the original PoC touched. The
// functionality tests give an honest holder a 1x1 LAND by writing `_owners[id]` (slot 4 mapping)
// and `_numNFTPerAddress[holder]` (slot 3 mapping) directly.
//
// Run: _shared/run_poc.sh 2022-02-Sandbox_exp -vv

interface ISandboxLandPatchTest {
    function _burn(address from, address owner, uint256 id) external;
    function _numNFTPerAddress(address) external view returns (uint256);
    function _owners(uint256) external view returns (uint256);
    function balanceOf(address owner) external view returns (uint256);
    function ownerOf(uint256 id) external view returns (address);
    function burn(uint256 id) external;
    function burnFrom(address from, uint256 id) external;
    function setApprovalForAll(address operator, bool approved) external;
    function transferFrom(address from, address to, uint256 id) external;
}

contract SandboxPatchTest is Test {
    ISandboxLandPatchTest internal constant LAND = ISandboxLandPatchTest(0x50f5474724e0Ee42D9a4e711ccFB275809Fd6d4a);
    address internal constant ATTACKER = 0x6FB0B915D0e10c3B2ae42a5DD879c3D995377A2C; // arbitrary caller
    address internal constant VICTIM = 0x9cfA73B8d300Ec5Bf204e4de4A58e5ee6B7dC93C;
    uint256 internal constant TOKEN_ID = 3738;
    uint256 internal constant BURNS = 100;
    uint256 internal constant BURNED = 2 ** 160; // Land's "burned, cannot mint again" marker
    uint256 internal constant SLOT_NUM_NFT = 3; // mapping(address => uint256) _numNFTPerAddress
    uint256 internal constant SLOT_OWNERS = 4; // mapping(uint256 => uint256) _owners
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x50f5474724e0ee42d9a4e711ccfb275809fd6d4a.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 14_163_041); // same fork as test/Sandbox_exp.sol
        vm.label(address(LAND), "Land");
        vm.label(ATTACKER, "attacker");
        vm.label(VICTIM, "victim");
    }

    function _applyPatch() internal {
        vm.etch(address(LAND), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Give `holder` the 1x1 LAND `id` (owner word + balance counter), as a mint would.
    function _giveLand(address holder, uint256 id) internal {
        vm.store(address(LAND), keccak256(abi.encode(id, SLOT_OWNERS)), bytes32(uint256(uint160(holder))));
        bytes32 balSlot = keccak256(abi.encode(holder, SLOT_NUM_NFT));
        vm.store(address(LAND), balSlot, bytes32(uint256(vm.load(address(LAND), balSlot)) + 1));
    }

    // ---------------------------------------------------------------------------------------
    // Control: on the original Land anyone can call _burn for the victim.
    function test_vulnerable_anyoneBurnsVictimLand() public {
        uint256 before = LAND._numNFTPerAddress(VICTIM);
        vm.startPrank(ATTACKER);
        for (uint256 i = 0; i < BURNS; i++) {
            LAND._burn(VICTIM, VICTIM, TOKEN_ID);
        }
        vm.stopPrank();
        uint256 afterBurns = LAND._numNFTPerAddress(VICTIM);
        emit log_named_uint("vulnerable: victim LAND before", before);
        emit log_named_uint("vulnerable: victim LAND after", afterBurns);
        assertEq(before, 2762);
        assertEq(afterBurns, before - BURNS, "the attacker took 100 off the victim's LAND count");
        assertEq(LAND._owners(TOKEN_ID), BURNED, "token 3738 is marked burned");
    }

    // ---------------------------------------------------------------------------------------
    // Patched: _burn is internal, so the selector no longer exists on Land.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(keccak256(address(LAND).code), keccak256(vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)))));
        uint256 before = LAND._numNFTPerAddress(VICTIM);
        uint256 ownerWordBefore = LAND._owners(TOKEN_ID);

        vm.startPrank(ATTACKER);
        for (uint256 i = 0; i < BURNS; i++) {
            vm.expectRevert(bytes("")); // no function matches the selector: empty revert
            LAND._burn(VICTIM, VICTIM, TOKEN_ID);
        }
        vm.stopPrank();

        emit log_named_uint("patched: victim LAND before", before);
        emit log_named_uint("patched: victim LAND after", LAND._numNFTPerAddress(VICTIM));
        assertEq(before, 2762);
        assertEq(LAND._numNFTPerAddress(VICTIM), before, "victim keeps all 2,762 LAND");
        assertEq(LAND._owners(TOKEN_ID), ownerWordBefore, "token 3738 is not marked burned");
    }

    /// The public burn paths still work for the owner and stay closed to strangers.
    function test_patched_holderCanStillBurn() public {
        _applyPatch();
        address holder = makeAddr("holder");
        uint256 id = 1; // 1x1 LAND at (x=1, y=0)
        _giveLand(holder, id);
        assertEq(LAND.ownerOf(id), holder);
        assertEq(LAND.balanceOf(holder), 1);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("not authorized to burn"));
        LAND.burnFrom(holder, id);
        assertEq(LAND.balanceOf(holder), 1, "a stranger cannot burn it through burnFrom");

        vm.prank(holder);
        LAND.burn(id);
        emit log_named_uint("patched: holder balance after own burn", LAND.balanceOf(holder));
        assertEq(LAND.balanceOf(holder), 0);
        assertEq(LAND._owners(id), BURNED, "burned by its owner");
        vm.expectRevert(bytes("token does not exist"));
        LAND.ownerOf(id);
    }

    /// An operator approved for all can burn with burnFrom, and transfers are unaffected.
    function test_patched_approvedOperatorBurnFromAndTransfer() public {
        _applyPatch();
        address holder = makeAddr("holder");
        address operator = makeAddr("operator");
        address buyer = makeAddr("buyer");
        _giveLand(holder, 1);
        _giveLand(holder, 2);

        vm.prank(holder);
        LAND.setApprovalForAll(operator, true);
        vm.prank(operator);
        LAND.burnFrom(holder, 1);
        assertEq(LAND._owners(1), BURNED, "operator burned token 1");

        vm.prank(holder);
        LAND.transferFrom(holder, buyer, 2);
        assertEq(LAND.ownerOf(2), buyer);
        assertEq(LAND.balanceOf(holder), 0);
        assertEq(LAND.balanceOf(buyer), 1);
    }
}
