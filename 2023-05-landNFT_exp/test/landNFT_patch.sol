// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Goldseed landNFT free-mint (May 2023).
//
// The fix (patch/fix.diff): landNFT.mint() keeps onlyMiner and also requires
// msg.sender == tx.origin, the contract-caller guard upgrade() already uses.
// The open Miner forwarder is a contract, so it can no longer mint. An
// authorized EOA still can. The patched runtime in patch/runtime/<address>.hex
// is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-05-landNFT_exp --match-path test/landNFT_patch.sol -vv

interface ILandMint {
    function mint(address player, uint256 amount) external;
    function totalSupply() external view returns (uint256);
    function miner(address account) external view returns (bool);
    function balanceOf(address owner) external view returns (uint256);
}

interface IMiner {
    function mint(address[] memory to, uint256[] memory value) external;
}

ILandMint constant LAND = ILandMint(0x1a62fe088F46561bE92BB5F6e83266289b94C154);
IMiner constant MINER = IMiner(0x2e599883715D2f92468Fa5ae3F9aab4E930E3aC7);

contract landNFTPatchTest is Test {
    // `miner` mapping is at storage slot index 21; keccak256(abi.encode(account, 21))
    // holds miner[account] (set to 1 for Miner in the fork state; the test sets it for alice).
    uint256 constant MINER_SLOT = 21;
    string constant PATCHED_RUNTIME = "patch/runtime/0x1a62fe088f46561be92bb5f6e83266289b94c154.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 28_208_132);
        vm.label(address(LAND), "landNFT");
        vm.label(address(MINER), "Miner");
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(address(LAND), code);
    }

    function _attack() internal {
        address[] memory to = new address[](1);
        to[0] = address(this);
        uint256[] memory amount = new uint256[](1);
        amount[0] = 200;
        MINER.mint(to, amount);
    }

    function onERC721Received(address, address, uint256, bytes memory) external pure returns (bytes4) {
        return landNFTPatchTest.onERC721Received.selector;
    }

    /// Control: the unpatched forwarder mints 200 land NFTs to this contract.
    function test_vulnerable_freeMint() public {
        uint256 supplyBefore = LAND.totalSupply();
        emit log_named_uint("vulnerable: supply before", supplyBefore);
        emit log_named_uint("vulnerable: attacker land before", LAND.balanceOf(address(this)));
        _attack();
        emit log_named_uint("vulnerable: attacker land after", LAND.balanceOf(address(this)));
        emit log_named_uint("vulnerable: supply after", LAND.totalSupply());
        assertEq(LAND.balanceOf(address(this)), 200, "vulnerable mint should give the attacker 200 land");
        assertEq(LAND.totalSupply(), supplyBefore + 200, "vulnerable mint should increase supply by 200");
    }

    /// The same Miner.mint([attacker], [200]) reverts, and no NFT is created.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = LAND.totalSupply();
        uint256 balBefore = LAND.balanceOf(address(this));
        emit log_named_uint("patched: supply before", supplyBefore);
        emit log_named_uint("patched: attacker land before", balBefore);

        vm.expectRevert(bytes("Address: The address cannot be a contract"));
        _attack();

        emit log_named_uint("patched: attacker land after", LAND.balanceOf(address(this)));
        emit log_named_uint("patched: supply after", LAND.totalSupply());
        assertEq(LAND.balanceOf(address(this)), balBefore, "attacker must not receive land");
        assertEq(LAND.totalSupply(), supplyBefore, "supply must stay unchanged");
    }

    /// An authorized EOA miner can still mint one land NFT to itself.
    function test_patched_authorizedEoaStillMints() public {
        _applyPatch();
        address alice = makeAddr("alice");
        bytes32 slot = keccak256(abi.encode(alice, MINER_SLOT));
        vm.store(address(LAND), slot, bytes32(uint256(1)));
        assertTrue(LAND.miner(alice), "alice is an authorized miner");

        uint256 supplyBefore = LAND.totalSupply();
        vm.prank(alice, alice);
        LAND.mint(alice, 1);

        emit log_named_uint("patched honest: alice land", LAND.balanceOf(alice));
        emit log_named_uint("patched honest: supply", LAND.totalSupply());
        assertEq(LAND.balanceOf(alice), 1, "alice receives one land NFT");
        assertEq(LAND.totalSupply(), supplyBefore + 1, "honest mint increases supply by 1");
    }
}
