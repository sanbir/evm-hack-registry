// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {Attacker} from "./ZkLinkNovaBridge_exp.sol";

// Patch verification for the zkLink Nova Arbitrator (Oct 2026).
//
// The fix (patch/fix.diff): Arbitrator.claimMessage() zeroes the transient finalizeMessageHash
// before it calls the source message service, and zeroes finalizeMessageHash and claiming right
// after it reads the hash. A second claim in the same transaction can no longer reuse the hash
// the first claim's receiveMessage callback left behind.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain implementation's exact compiler settings (via-IR, cancun),
// immutables carried over; it is built by crypto-training's scripts/build-poc-patch.mjs and is
// the same code the EVM Playground runs in "Patched" mode. It is etched over the Arbitrator
// implementation behind the proxy.
//
// Run offline: _shared/run_poc.sh 2026-10-ZkLinkNovaBridge_exp --match-path test/ZkLinkNovaBridge_patch.sol -vv

interface ISyncL2TxHashRelayerP {
    function claimPrimaryChainSyncL2TxHashMessage(
        address sourceChainCanonicalMessageService,
        bytes calldata sourceChainClaimCallData,
        address secondaryChainL1Gateway,
        bytes32 secondaryChainL2TxHash,
        bytes32 primaryChainL2TxHash,
        bytes calldata forwardParams
    ) external payable;
}

interface IArbitratorP {
    function relayers(address) external view returns (bool);
}

interface IZkLinkP {
    function totalBatchesExecuted() external view returns (uint256);
}

/// An honest relayer user: one genuine Linea claim through the public relayer (the same
/// historical claim bytes the PoC uses for its first, legitimate call).
contract GenuineClaimer {
    ISyncL2TxHashRelayerP constant RELAYER = ISyncL2TxHashRelayerP(0x0FDC28e64772a70109d10fd068f859cFa7Dea2c6);
    address constant MESSAGE_PROXY = 0xd19d4B5d358258f05D7B411E21A1460D11B0876F;
    address constant GATEWAY = 0x83Bc7394738A7A084081aF22EEC0051908c0055c;
    bytes32 constant SEC_L2TXHASH = 0x25754f570125e0f3e6b56827aae2ae7c5875a2044996f6f455569bd02bbffadc;
    bytes32 constant PRI_L2TXHASH = 0xe9ec340b8d65c0ad35a637e9427060bd097b840dca668ddbaf1c40c4b146ba52;
    bytes constant CLAIM_A = hex"6463fb2a00000000000000000000000000000000000000000000000000000000000000200000000000000000000000000000000000000000000000000000000000000140000000000000000000000000000000000000000000000000000000000001a87a00000000000000000000000000000000000000000000000000000000000000010000000000000000000000007b5780d6df85a7df96a3e1a019639a1dbde937db000000000000000000000000803460416c2682ac54fccf03ef77b10a12f2809b00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000aca0655a11200a80d33d0e48786317304cde5718a9fb0e303e7083c597fb420fe3aeb366f136e9c034831bd304584432b10e95cf00000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000005104f565663a59e1bc500f935ecb6f9b6146d5fa76f77dca3d6ebd0871b6442c9ad3228b676f7d3cd4284a5443f17f1962b36e491b30a40b2405849e597ba5fb5b4c11951957c6f8f642c4af61cd6b24640fec6dc7fc607ee8206a99e92410d3021ddb9a356815c3fac1026b6dec5df3124afbadb485c9ba5a3e3398a04b7ba85e58769b32a1beaf1ea27375a44095a0d1fb664ce2dd358e7fcbfb78c26a1934400000000000000000000000000000000000000000000000000000000000001c4031e7b6100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000040000000000000000000000000000000000000000000000000000000000000016000000000000000000000000000000000000000000000000000000000000000200000000000000000000000000000000000000000000000000000000000000001000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000e000000000000000000000000083bc7394738a7a084081af22eec0051908c0055c000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000600000000000000000000000000000000000000000000000000000000000000044e0a1bf7225754f570125e0f3e6b56827aae2ae7c5875a2044996f6f455569bd02bbffadce9ec340b8d65c0ad35a637e9427060bd097b840dca668ddbaf1c40c4b146ba520000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";
    bytes constant FORWARD_A = hex"0000000000000000000000000000000000000000000000000000000000000020000000000000000000000000000000000000000000000000000000000000000100000000000000000000000000000000000000000000000000000000000000200000000000000000000000000000000000000000000000000000000000000060000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000400000000000000000000000000000000000000000000000000000000000000000";

    function claim() external {
        RELAYER.claimPrimaryChainSyncL2TxHashMessage(
            MESSAGE_PROXY, CLAIM_A, GATEWAY, SEC_L2TXHASH, PRI_L2TXHASH, FORWARD_A
        );
    }
}

contract ZkLinkNovaBridgePatchTest is Test {
    address constant ARBITRATOR_PROXY = 0x1Ee09A2cAa0813A5183f90F5a6d0E4871f4C6002;
    address constant ARBITRATOR_IMPL = 0x7a0Bb4805EcB7fD3C8DAbbE4AFa0E91cB1761E34;
    address constant RELAYER = 0x0FDC28e64772a70109d10fd068f859cFa7Dea2c6;
    address constant ZKLINK = 0x5fD9F73286b7E8683Bab45019C94553b93e015Cf;
    address constant BRIDGE = 0xAd16eDCF7DEB7e90096A259c81269d811544B6B6;
    address constant RECIPIENT = 0xaCA0655a11200A80d33D0E48786317304cDE5718;
    string constant PATCHED_RUNTIME = "patch/runtime/0x7a0bb4805ecb7fd3c8dabbe4afa0e91cb1761e34.hex";

    uint256 constant FORK_BLOCK = 26294187; // same block as the PoC
    uint256 constant ETH_DRAIN = 22431294525563808989;
    address constant PUFETH = 0xD9A442856C234a39a81a089C06451EBAa4306a72; // first token withdrawn
    uint256 constant PUFETH_DRAIN = 245737898851061074796;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    uint256 constant USDC_DRAIN = 18113448053;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(ARBITRATOR_PROXY, "Arbitrator");
        vm.label(ARBITRATOR_IMPL, "ArbitratorImpl");
        vm.label(RELAYER, "SyncL2TxHashRelayer");
        vm.label(ZKLINK, "ZkLink");
        vm.label(BRIDGE, "L1ERC20Bridge");
    }

    function _applyPatch() internal {
        vm.etch(ARBITRATOR_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original Arbitrator the same attack installs the batch-116409 root and
    /// drains the escrow.
    function test_vulnerable_exploitDrainsEscrow() public {
        uint256 ethBefore = RECIPIENT.balance;
        uint256 pufBefore = IERC20(PUFETH).balanceOf(RECIPIENT);
        uint256 usdcBefore = IERC20(USDC).balanceOf(RECIPIENT);
        uint256 batchesBefore = IZkLinkP(ZKLINK).totalBatchesExecuted();

        Attacker attacker = new Attacker();
        attacker.attack();

        emit log_named_uint("vulnerable: totalBatchesExecuted before", batchesBefore);
        emit log_named_uint("vulnerable: totalBatchesExecuted after", IZkLinkP(ZKLINK).totalBatchesExecuted());
        emit log_named_decimal_uint("vulnerable: ETH to recipient", RECIPIENT.balance - ethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pufETH to recipient", IERC20(PUFETH).balanceOf(RECIPIENT) - pufBefore, 18);
        emit log_named_decimal_uint("vulnerable: USDC to recipient", IERC20(USDC).balanceOf(RECIPIENT) - usdcBefore, 6);
        assertEq(RECIPIENT.balance - ethBefore, ETH_DRAIN, "ETH drained");
        assertEq(IERC20(PUFETH).balanceOf(RECIPIENT) - pufBefore, PUFETH_DRAIN, "pufETH drained");
        assertEq(IERC20(USDC).balanceOf(RECIPIENT) - usdcBefore, USDC_DRAIN, "USDC drained");
    }

    /// The patched Arbitrator: the second claim finds no hash and reverts, so no root is installed
    /// and no withdrawal is paid.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 ethBefore = RECIPIENT.balance;
        uint256 zkLinkEthBefore = ZKLINK.balance;
        uint256 pufBefore = IERC20(PUFETH).balanceOf(RECIPIENT);
        uint256 bridgePufBefore = IERC20(PUFETH).balanceOf(BRIDGE);
        uint256 usdcBefore = IERC20(USDC).balanceOf(RECIPIENT);
        uint256 bridgeUsdcBefore = IERC20(USDC).balanceOf(BRIDGE);
        uint256 batchesBefore = IZkLinkP(ZKLINK).totalBatchesExecuted();

        Attacker attacker = new Attacker();
        vm.expectRevert(bytes("Incorrect finalize data"));
        attacker.attack();

        emit log_named_uint("patched: totalBatchesExecuted", IZkLinkP(ZKLINK).totalBatchesExecuted());
        emit log_named_decimal_uint("patched: ZkLink ETH", ZKLINK.balance, 18);
        emit log_named_decimal_uint("patched: bridge pufETH", IERC20(PUFETH).balanceOf(BRIDGE), 18);
        emit log_named_decimal_uint("patched: bridge USDC", IERC20(USDC).balanceOf(BRIDGE), 6);
        assertEq(IZkLinkP(ZKLINK).totalBatchesExecuted(), batchesBefore, "no batch root installed");
        assertEq(RECIPIENT.balance, ethBefore, "recipient got no ETH");
        assertEq(ZKLINK.balance, zkLinkEthBefore, "ZkLink keeps its ETH");
        assertEq(IERC20(PUFETH).balanceOf(RECIPIENT), pufBefore, "recipient got no pufETH");
        assertEq(IERC20(PUFETH).balanceOf(BRIDGE), bridgePufBefore, "bridge keeps its pufETH");
        assertEq(IERC20(USDC).balanceOf(RECIPIENT), usdcBefore, "recipient got no USDC");
        assertEq(IERC20(USDC).balanceOf(BRIDGE), bridgeUsdcBefore, "bridge keeps its USDC");
    }

    /// The patch keeps the relay working: a genuine Linea claim through the relayer still
    /// authenticates via receiveMessage and forwards syncL2TxHash to ZkLink.
    function test_patched_genuineClaimStillRelays() public {
        _applyPatch();
        assertTrue(IArbitratorP(ARBITRATOR_PROXY).relayers(RELAYER), "relayer whitelisted at the fork");
        GenuineClaimer claimer = new GenuineClaimer();

        vm.recordLogs();
        claimer.claim();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 fromZkLink;
        uint256 fromArbitrator;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == ZKLINK) ++fromZkLink;
            if (logs[i].emitter == ARBITRATOR_PROXY) ++fromArbitrator;
        }
        emit log_named_uint("patched: logs from ZkLink (SyncL2TxHash)", fromZkLink);
        emit log_named_uint("patched: logs from Arbitrator (MessageForwarded)", fromArbitrator);
        assertGt(fromZkLink, 0, "syncL2TxHash reached ZkLink");
        assertGt(fromArbitrator, 0, "Arbitrator forwarded the message");
    }
}
