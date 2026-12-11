// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch test for the Poly Network exploit (Ethereum leg, block 12,996,658).
// The vulnerable EthCrossChainManager (0x838b...8270) has no verified source on Etherscan; its
// source is polynetwork/eth-contracts at commit fe598ae, which recompiles (solc 0.5.17, optimizer
// 200 runs) to the deployed runtime byte-for-byte apart from the metadata hash. The patched copy
// (patch/src/contracts/core/cross_chain_manager/logic/EthCrossChainManager.sol) is compiled with the
// same settings into patch/runtime/0x838b...8270.hex, which this test etches over the deployed code.

interface IEthCrossChainManagerPatched {
    function verifyHeaderAndExecuteTx(
        bytes calldata proof,
        bytes calldata rawHeader,
        bytes calldata headerProof,
        bytes calldata curRawHeader,
        bytes calldata headerSig
    ) external returns (bool);
    function whiteLister() external view returns (address);
    function whiteListContractMethodMap(address toContract, bytes calldata method) external view returns (bool);
    function setContractMethodWhiteList(address toContract, bytes calldata method, bool allowed) external;
}

interface IEthCrossChainDataLike {
    function getCurEpochConPubKeyBytes() external view returns (bytes memory);
    function putCurEpochConPubKeyBytes(bytes calldata curEpochPkBytes) external returns (bool);
}

contract PolyNetworkPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x838bf9e95cb12dd76a54c9f9d2e3082eaf928270.hex";

    address constant EXPLOITER = 0xC8a65Fadf0e0dDAf421F28FEAb69Bf6E2E589963;
    address constant ECCM = 0x838bf9E95CB12Dd76a54C9f9D2E3082EAF928270; // EthCrossChainManager (patched)
    address constant ECCD = 0xcF2afe102057bA5c16f899271045a0A37fCb10f2; // EthCrossChainData (keeper keys)
    address constant LOCK_PROXY = 0x250e76987d838a75310c34bf422ea9f1AC4Cc906; // LockProxy (ETH vault)
    // Stands in for the account that deploys the patched manager (its constructor sets whiteLister = msg.sender).
    address constant WHITELISTER = address(0xB0B);

    uint256 constant DRAINED = 2_857_486_346_845_890_372_134; // wei LockProxy.unlock pays out in the attack
    // ECCD keeper bytes after message #1: one keeper, the attacker's key 0xA87f...a00B.
    bytes constant ATTACKER_KEEPERS = hex"010000000000000014a87fb85a93ca072cd4e5f0d4f178bc831df8a00b";

    // Message #1 (same arguments as test/PolyNetwork_exp.sol): toContract = ECCD, method "f1121318093",
    // whose selector collides with putCurEpochConPubKeyBytes(bytes).
    bytes constant KEY_SWAP_PROOF =
        hex"af2080cc978479eb082e1e656993c63dee7a5d08a00dc2b2aab88bc0e465cfa0721a0300000000000000200c28ffffaa7c5602285476ad860c54039782f8f20bd3677ba3d5250661ba71f708ea3100000000000014e1a18842891f8e82a5e6e5ad0a06d8448fe2f407020000000000000014cf2afe102057ba5c16f899271045a0a37fcb10f20b66313132313331383039331d010000000000000014a87fb85a93ca072cd4e5f0d4f178bc831df8a00b01362cad381a1e2432383300391908794fb71a2acd717d2f1565a40e7f8d36f9d5017b5baaca2a25e97f5afa40e98f87b0eca2eb0e9e7f24684d1b56db214aa51b3301ee1671b66cad1415453c0544d7e4425c1632e1b7dfdae3bd642ed7954e9f9b0d";
    bytes constant KEY_SWAP_RAW_HEADER =
        hex"0000000000000000000000008446719cbe62cf6fb9e3fb95a6c12882c5a3d885ad1dd8f2785e48d617d12708d38136a7df909f371a9f835d3ad58637e0dbc2f3e0f4bb60228730a46f77839a773046bcc14f6079db9033d0ab6176f171384070729fbfd2086a418e7e057717f3e67f4b67c999d13c258e5657f4dc0b5553e1836d0d81d1bff05b621053834bc7471261843aa80030451454a4f4b560fd13017b226c6561646572223a332c227672665f76616c7565223a22424851706a716f325767494d616a7a5a5a6c4158507951506c7a3357456e4a534e7470682b35416346376f37654b784e48486742704156724e54666f674c73485264394c7a544a5666666171787036734a637570324d303d222c227672665f70726f6f66223a226655346f56364462526d543264744d5254397a326b366853314f6f42584963397a72544956784974576348652f4b56594f2b58384f5167746143494d676139682f59615548564d514e554941326141484f664d545a773d3d222c226c6173745f636f6e6669675f626c6f636b5f6e756d223a31303938303030302c226e65775f636861696e5f636f6e666967223a6e756c6c7d0000000000000000000000000000000000000000";
    bytes constant KEY_SWAP_SIG =
        hex"7e3359dec445d7d49b80d9999ef2e34f01b6526f2a0b848fcb223201b21ced0e51bece6815510bf7283e98175c0bdfde8b5b1bdc38beef5e7b8ab1b8e8d1b2c900428e40826b3606e0b684d66e9406a5c0d69c16a5cbda8fefe176716f3286e872361ed29bd945b56d5af3a8c581d2b627f679061282f11a6e9b021fe3426faece00e09479bd3581f9eb27be273a761c509f6f20bde1c6a4187fa082c4e55b2f07684034b50075441c51cfc3061879bcf04e5a256b21379f67a2dc0643843bf6438000";

    // Message #2 (same arguments as test/PolyNetwork_exp.sol): LockProxy.unlock 2,857.49 ETH to the exploiter,
    // signed by the attacker's key.
    bytes constant UNLOCK_PROOF =
        hex"b12094821f19c671e4c557c358d0780bd2030f3c909df3cb6933607077b9e57d89bd0a00000000000000010001001434d4a23a1fc0c694f0d74ddaf9d8d564cfe2d430020000000000000014250e76987d838a75310c34bf422ea9f1ac4cc90606756e6c6f636b4a14000000000000000000000000000000000000000014c8a65fadf0e0ddaf421f28feab69bf6e2e5899632662f145d8d496e79a0000000000000000000000000000000000000000000000";
    bytes constant UNLOCK_RAW_HEADER =
        hex"00000000020000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000afc014478ad573eaa072aaf625f990b01b1f0733b6070d2e38770f74c4d5fac900000000000000000000000000000000000000000000000000000000000000000000000000ca9a3b020000000000000001000000000000000000000000000000000000000000000000000000000000000000";
    bytes constant UNLOCK_SIG =
        hex"0c6539f57b9bd2138b003744d9bd94375111bd0137525073b5b3967b7089d98f47236cea76488260b74cb587dbbeb7c5f35a056a5cf5b63649cd90ff487f386401";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 12_996_658);
    }

    function _applyPatch() internal {
        vm.etch(ECCM, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
        // vm.etch does not run the constructor: set what the patched constructor sets
        // (whiteLister = msg.sender, slot 2) ...
        vm.store(ECCM, bytes32(uint256(2)), bytes32(uint256(uint160(WHITELISTER))));
        // ... and allow-list the business call the bridge uses on Ethereum, as Poly's redeploy did
        // for LockProxy: method "unlock".
        vm.prank(WHITELISTER);
        IEthCrossChainManagerPatched(ECCM).setContractMethodWhiteList(LOCK_PROXY, bytes("unlock"), true);
    }

    function _keySwap() internal {
        vm.prank(EXPLOITER);
        IEthCrossChainManagerPatched(ECCM).verifyHeaderAndExecuteTx(
            KEY_SWAP_PROOF, KEY_SWAP_RAW_HEADER, hex"", hex"", KEY_SWAP_SIG
        );
    }

    function _unlock() internal {
        vm.prank(EXPLOITER);
        IEthCrossChainManagerPatched(ECCM).verifyHeaderAndExecuteTx(UNLOCK_PROOF, UNLOCK_RAW_HEADER, hex"", hex"", UNLOCK_SIG);
    }

    // Control: on the original code the keeper key is replaced and the vault pays the exploiter.
    function test_vulnerable_keeperKeyHijackedAndVaultDrained() public {
        uint256 vaultBefore = LOCK_PROXY.balance;
        uint256 exploiterBefore = EXPLOITER.balance;

        _keySwap();
        assertEq(IEthCrossChainDataLike(ECCD).getCurEpochConPubKeyBytes(), ATTACKER_KEEPERS);

        _unlock();
        emit log_named_uint("exploiter ETH gained (wei)", EXPLOITER.balance - exploiterBefore);
        assertEq(EXPLOITER.balance - exploiterBefore, DRAINED);
        assertEq(vaultBefore - LOCK_PROXY.balance, DRAINED);
    }

    // Same two messages against the patched manager: ECCD is not an allow-listed target, so message #1
    // reverts, the keepers stay Poly's, and message #2 (signed by the attacker's key) fails verification.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        bytes memory keepersBefore = IEthCrossChainDataLike(ECCD).getCurEpochConPubKeyBytes();
        uint256 vaultBefore = LOCK_PROXY.balance;
        uint256 exploiterBefore = EXPLOITER.balance;

        vm.expectRevert(bytes("Invalid to contract or method"));
        _keySwap();
        assertEq(IEthCrossChainDataLike(ECCD).getCurEpochConPubKeyBytes(), keepersBefore);
        assertTrue(keccak256(keepersBefore) != keccak256(ATTACKER_KEEPERS));

        vm.expectRevert(bytes("Verify poly chain header signature failed!"));
        _unlock();

        assertEq(LOCK_PROXY.balance, vaultBefore);
        assertEq(EXPLOITER.balance, exploiterBefore);
        emit log_named_uint("LockProxy ETH kept (wei)", LOCK_PROXY.balance);
    }

    // A message signed by the current keeper set and addressed to an allow-listed target + method
    // (LockProxy.unlock) still executes. To have such a signed message on this fork, the keeper set is
    // rotated through ECCD's owner (the manager) to the key that signed message #2.
    function test_patched_allowListedUnlockStillExecutes() public {
        _applyPatch();
        assertTrue(IEthCrossChainManagerPatched(ECCM).whiteListContractMethodMap(LOCK_PROXY, bytes("unlock")));
        assertFalse(IEthCrossChainManagerPatched(ECCM).whiteListContractMethodMap(ECCD, bytes("f1121318093")));

        vm.prank(ECCM);
        IEthCrossChainDataLike(ECCD).putCurEpochConPubKeyBytes(ATTACKER_KEEPERS);

        uint256 vaultBefore = LOCK_PROXY.balance;
        uint256 recipientBefore = EXPLOITER.balance;
        _unlock();
        assertEq(EXPLOITER.balance - recipientBefore, DRAINED);
        assertEq(vaultBefore - LOCK_PROXY.balance, DRAINED);
    }

    // Only the whiteLister manages the allow-list; removing an entry stops dispatch to it.
    function test_patched_onlyWhiteListerManagesAllowList() public {
        _applyPatch();
        assertEq(IEthCrossChainManagerPatched(ECCM).whiteLister(), WHITELISTER);

        vm.prank(EXPLOITER);
        vm.expectRevert(bytes("Not whiteLister"));
        IEthCrossChainManagerPatched(ECCM).setContractMethodWhiteList(ECCD, bytes("f1121318093"), true);

        vm.prank(WHITELISTER);
        IEthCrossChainManagerPatched(ECCM).setContractMethodWhiteList(LOCK_PROXY, bytes("unlock"), false);
        assertFalse(IEthCrossChainManagerPatched(ECCM).whiteListContractMethodMap(LOCK_PROXY, bytes("unlock")));

        vm.prank(ECCM);
        IEthCrossChainDataLike(ECCD).putCurEpochConPubKeyBytes(ATTACKER_KEEPERS);
        uint256 vaultBefore = LOCK_PROXY.balance;
        vm.expectRevert(bytes("Invalid to contract or method"));
        _unlock();
        assertEq(LOCK_PROXY.balance, vaultBefore);
    }
}
