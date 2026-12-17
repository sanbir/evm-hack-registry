// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the AzukiDAO (Bean) signature replay, July 2023.
//
// The fix (patch/fix.diff): claim() requires !signatureClaimed[_signature] before it
// marks the signature used and pays out. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-07-AzukiDAO_exp --match-path test/AzukiDAO_patch.sol -vv

interface IBeanPatch {
    function claim(
        address[] memory _contracts,
        uint256[] memory _amounts,
        uint256[] memory _tokenIds,
        uint256 _claimAmount,
        uint256 _endTime,
        bytes memory _signature
    ) external;
    function balanceOf(address) external view returns (uint256);
    function owner() external view returns (address);
    function signatureClaimed(bytes memory) external view returns (bool);
    function setSignatureManager(address) external;
    function setContractSupports(address[] memory, bool[] memory) external;
}

/// Minimal NFT for the honest-user test: `holder` owns every token id.
contract MockNFT {
    address public immutable holder;

    constructor(address _holder) {
        holder = _holder;
    }

    function ownerOf(uint256) external view returns (address) {
        return holder;
    }
}

contract AzukiDAOPatchTest is Test {
    IBeanPatch constant BEAN = IBeanPatch(0x8189AFBE7b0e81daE735EF027cd31371b3974FeB);
    address constant AZUKI = 0xED5AF388653567Af2F388E6224dC7C4b3241C544;
    address constant ELEMENTAL = 0xB6a37b5d14D502c3Ab0Ae6f3a0E058BC9517786e;
    address constant BEANZ = 0x306b1ea3ecdf94aB739F1910bbda052Ed4A9f949;
    address constant ATTACKER = 0x85D231C204B82915c909A05847CCa8557164c75e;
    uint256 constant CLAIM_AMOUNT = 31_250 * 1e18;
    uint256 constant END_TIME = 1_688_142_867;
    string constant PATCHED_RUNTIME = "patch/runtime/0x8189afbe7b0e81dae735ef027cd31371b3974feb.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_593_308);
        vm.label(address(BEAN), "Bean");
        vm.label(ATTACKER, "Azuki DAO Exploiter");
    }

    function _applyPatch() internal {
        vm.etch(address(BEAN), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attackArgs()
        internal
        pure
        returns (address[] memory contracts, uint256[] memory amounts, uint256[] memory tokenIds, bytes memory sig)
    {
        bytes32 r = 0xd044373fa377c3af4a854829176d14eebc23d96c342401b294f3491f0616559c;
        bytes32 s = 0x341d0ad6bccd30ed1d09d1b778a4f91738d5105f3986c7e6de9f9df847c90c93;
        uint8 v = 27;
        sig = abi.encodePacked(r, s, v);
        contracts = new address[](3);
        contracts[0] = AZUKI;
        contracts[1] = ELEMENTAL;
        contracts[2] = BEANZ;
        amounts = new uint256[](3);
        amounts[0] = 1;
        tokenIds = new uint256[](1);
        tokenIds[0] = 3748;
    }

    /// The DeFiHackLabs attack from test/AzukiDAO_exp.sol: 200 identical claim() calls.
    function _attack(uint256 times) internal {
        (address[] memory contracts, uint256[] memory amounts, uint256[] memory tokenIds, bytes memory sig) =
            _attackArgs();
        vm.startPrank(ATTACKER);
        for (uint256 i; i < times; ++i) {
            BEAN.claim(contracts, amounts, tokenIds, CLAIM_AMOUNT, END_TIME, sig);
        }
        vm.stopPrank();
    }

    /// Control: the unpatched contract pays the same signature 200 times.
    function test_vulnerable_replayDrainsReserve() public {
        uint256 attackerBefore = BEAN.balanceOf(ATTACKER);
        uint256 reserveBefore = BEAN.balanceOf(address(BEAN));
        _attack(200);
        uint256 gained = BEAN.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker BEAN gained", gained, 18);
        emit log_named_decimal_uint("vulnerable: reserve lost", reserveBefore - BEAN.balanceOf(address(BEAN)), 18);
        assertEq(gained, 200 * CLAIM_AMOUNT, "vulnerable Bean pays every replay");
    }

    /// The patched contract: the signature is already marked used, so the replay reverts
    /// and neither the attacker nor the reserve balance moves.
    function test_patched_exploitBlocked() public {
        (,,, bytes memory sig) = _attackArgs();
        assertTrue(BEAN.signatureClaimed(sig), "signature already redeemed on-chain before the fork block");
        _applyPatch();
        uint256 attackerBefore = BEAN.balanceOf(ATTACKER);
        uint256 reserveBefore = BEAN.balanceOf(address(BEAN));
        emit log_named_decimal_uint("patched: attacker BEAN before", attackerBefore, 18);
        emit log_named_decimal_uint("patched: reserve before", reserveBefore, 18);

        (address[] memory contracts, uint256[] memory amounts, uint256[] memory tokenIds,) = _attackArgs();
        for (uint256 i; i < 200; ++i) {
            vm.prank(ATTACKER);
            vm.expectRevert("signature already used");
            BEAN.claim(contracts, amounts, tokenIds, CLAIM_AMOUNT, END_TIME, sig);
        }

        emit log_named_decimal_uint("patched: attacker BEAN after", BEAN.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: reserve after", BEAN.balanceOf(address(BEAN)), 18);
        assertEq(BEAN.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(BEAN.balanceOf(address(BEAN)), reserveBefore, "claim reserve intact");
    }

    /// The patch keeps claims working: a fresh signature pays exactly once, its replay
    /// reverts, and a second distinct signature for the same holder still pays.
    function test_patched_freshSignatureClaimsOnce() public {
        _applyPatch();
        (address signer, uint256 signerKey) = makeAddrAndKey("signatureManager");
        address alice = makeAddr("alice");
        MockNFT nft = new MockNFT(alice);

        address[] memory supported = new address[](1);
        supported[0] = address(nft);
        bool[] memory enables = new bool[](1);
        enables[0] = true;
        vm.startPrank(BEAN.owner());
        BEAN.setSignatureManager(signer);
        BEAN.setContractSupports(supported, enables);
        vm.stopPrank();

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;
        uint256[] memory tokenIds = new uint256[](1);
        tokenIds[0] = 7;
        uint256 amount = 1_000e18;
        uint256 endTime = block.timestamp + 1 days;

        bytes memory sig1 = _sign(signerKey, alice, supported, tokenIds, amount, endTime);
        vm.prank(alice);
        BEAN.claim(supported, amounts, tokenIds, amount, endTime, sig1);
        assertEq(BEAN.balanceOf(alice), amount, "first claim pays");
        assertTrue(BEAN.signatureClaimed(sig1), "signature marked used");

        vm.prank(alice);
        vm.expectRevert("signature already used");
        BEAN.claim(supported, amounts, tokenIds, amount, endTime, sig1);
        assertEq(BEAN.balanceOf(alice), amount, "replay pays nothing");

        bytes memory sig2 = _sign(signerKey, alice, supported, tokenIds, amount, endTime + 1);
        vm.prank(alice);
        BEAN.claim(supported, amounts, tokenIds, amount, endTime + 1, sig2);
        assertEq(BEAN.balanceOf(alice), 2 * amount, "a new signature still pays");
    }

    function _sign(
        uint256 key,
        address claimant,
        address[] memory contracts,
        uint256[] memory tokenIds,
        uint256 amount,
        uint256 endTime
    ) internal pure returns (bytes memory) {
        bytes32 message = keccak256(abi.encodePacked(claimant, contracts, tokenIds, amount, endTime));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", message));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }
}
