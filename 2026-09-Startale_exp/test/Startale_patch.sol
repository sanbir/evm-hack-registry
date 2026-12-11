// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.16;

// The PoC's own contracts (LegitBootstrap, EvilBootstrap, StartaleExploit) and interfaces, reused unchanged.
import "./Startale_exp.sol";

// Patch verification for the Startale ERC-7579 account re-initialization drain (Ethereum, Sep 2026).
//
// The fix (patch/fix.diff): Initializable.requireInitializable() clears the transient INIT_SLOT flag
// (tstore(slot, 0)) right after the check passes, so the flag AccountProxy's constructor sets is used
// up by the constructor's own initializeAccount and a second initializeAccount in the same tx reverts
// with NotInitializable(). This is the Initializable.sol Startale shipped in its v1.0.1 implementation
// (0x000006B2874cf8a9bbe24fA1C3A32225AE826951). The patched runtime in patch/runtime/<address>.hex is the
// patched source compiled with the on-chain v1.0.0 implementation's exact compiler settings, immutables
// carried over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. Accounts are proxies, so etching the implementation patches all of them.
//
// Run offline: _shared/run_poc.sh 2026-09-Startale_exp --match-path test/Startale_patch.sol -vv

interface IECDSAValidatorView {
    function getOwner(address smartAccount) external view returns (address);
}

interface IStartaleExecute {
    function execute(bytes32 mode, bytes calldata executionCalldata) external payable;
}

/// An honest batch deployer: creates several accounts for their owners in ONE transaction (the
/// constructor), the same shape as the attack but without the second init.
contract HonestBatchDeployer {
    constructor(IStartaleAccountFactory factory, bytes[] memory initDatas, bytes32[] memory salts) {
        for (uint256 i; i < initDatas.length; ++i) {
            factory.createAccount(initDatas[i], salts[i]);
        }
    }
}

contract StartalePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x000000b8f5f723a680d3d7ee624fe0bc84a6e05a.hex";
    address constant IMPL = 0x000000b8f5f723A680d3D7EE624Fe0bC84a6E05A;
    address constant ENTRY_POINT = 0x0000000071727De22E5E9d8BAf0edAc6f37da032;
    IStartaleAccountFactory constant FACTORY = IStartaleAccountFactory(0x0000003B3E7b530b4f981aE80d9350392Defef90);
    address constant ECDSA_VALIDATOR = 0x00000072F286204Bb934eD49D8969E86F7dEC7b1;
    IERC20 constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    bytes4 constant NOT_INITIALIZABLE = 0xaed59595; // Initializable.NotInitializable()

    // Real pre-funded balances of the first three victim accounts in the example tx (6 decimals).
    uint256[3] amounts = [uint256(10_100_000), 11_145_075, 11_310_486];
    uint256 constant TOTAL = 32_555_561;

    LegitBootstrap legitBootstrap;
    EvilBootstrap evilBootstrap;
    address recipient = makeAddr("collector");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_987_505); // same block as the PoC
        vm.label(IMPL, "StartaleSmartAccount (impl)");
        vm.label(address(FACTORY), "StartaleAccountFactory");
        vm.label(address(USDC), "USDC");
        legitBootstrap = new LegitBootstrap();
        evilBootstrap = new EvilBootstrap();
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _legitInit(address owner) internal view returns (bytes memory) {
        return abi.encode(
            address(legitBootstrap), abi.encodeWithSelector(LegitBootstrap.init.selector, ECDSA_VALIDATOR, owner)
        );
    }

    /// The PoC's victims: three owners, three salts, three counterfactual accounts pre-funded with the
    /// real victim amounts (deal stands in for the victims' own transfers).
    function _victims()
        internal
        returns (address[] memory owners, bytes32[] memory salts, address[] memory predicted)
    {
        owners = new address[](3);
        salts = new bytes32[](3);
        predicted = new address[](3);
        for (uint256 i; i < 3; ++i) {
            owners[i] = address(uint160(0xB0B0000 + i));
            salts[i] = keccak256(abi.encode("startale-victim", i));
            predicted[i] = FACTORY.computeAccountAddress(_legitInit(owners[i]), salts[i]);
            deal(address(USDC), predicted[i], amounts[i]);
        }
    }

    function _deployExploit(address[] memory owners, bytes32[] memory salts) internal {
        new StartaleExploit(
            FACTORY,
            ECDSA_VALIDATOR,
            address(legitBootstrap),
            address(evilBootstrap),
            address(USDC),
            recipient,
            owners,
            salts
        );
    }

    /// Control: the unpatched implementation lets the exploit re-init and sweep every account.
    function test_vulnerable_reinitSweepsPrefundedAccounts() public {
        (address[] memory owners, bytes32[] memory salts, address[] memory predicted) = _victims();
        _deployExploit(owners, salts);
        emit log_named_decimal_uint("vulnerable: collector USDC", USDC.balanceOf(recipient), 6);
        assertEq(USDC.balanceOf(recipient), TOTAL, "vulnerable: all three accounts swept");
        for (uint256 i; i < 3; ++i) {
            assertEq(USDC.balanceOf(predicted[i]), 0, "vulnerable: account emptied");
        }
    }

    /// The same attack against the patched implementation: the second initializeAccount reverts with
    /// NotInitializable(), the whole deployment unwinds and every account keeps its USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (address[] memory owners, bytes32[] memory salts, address[] memory predicted) = _victims();

        vm.expectRevert(abi.encodeWithSelector(NOT_INITIALIZABLE));
        _deployExploit(owners, salts);

        emit log_named_decimal_uint("patched: collector USDC", USDC.balanceOf(recipient), 6);
        assertEq(USDC.balanceOf(recipient), 0, "patched: collector gets nothing");
        uint256 kept;
        for (uint256 i; i < 3; ++i) {
            assertEq(USDC.balanceOf(predicted[i]), amounts[i], "patched: account keeps its pre-funding");
            kept += USDC.balanceOf(predicted[i]);
        }
        emit log_named_decimal_uint("patched: USDC still in the 3 accounts", kept, 6);
        assertEq(kept, TOTAL);
    }

    /// The patch keeps account creation working: several accounts created in one transaction are each
    /// initialized for their owner, keep their pre-funding, and the owner's account can still execute.
    function test_patched_batchCreateInitializesAndExecutes() public {
        _applyPatch();
        (address[] memory owners, bytes32[] memory salts, address[] memory predicted) = _victims();
        bytes[] memory inits = new bytes[](3);
        for (uint256 i; i < 3; ++i) {
            inits[i] = _legitInit(owners[i]);
        }

        new HonestBatchDeployer(FACTORY, inits, salts);

        for (uint256 i; i < 3; ++i) {
            assertGt(predicted[i].code.length, 0, "account deployed");
            assertTrue(IStartaleSmartAccount(predicted[i]).isInitialized(), "account initialized");
            assertEq(IECDSAValidatorView(ECDSA_VALIDATOR).getOwner(predicted[i]), owners[i], "owner registered");
            assertEq(USDC.balanceOf(predicted[i]), amounts[i], "pre-funding intact");
        }

        // A validated user operation reaches execute() through the EntryPoint: move account 0's USDC to its owner.
        bytes memory call = abi.encodePacked(
            address(USDC), uint256(0), abi.encodeWithSelector(IERC20.transfer.selector, owners[0], amounts[0])
        );
        vm.prank(ENTRY_POINT);
        IStartaleExecute(predicted[0]).execute(bytes32(0), call); // single call, default exec type
        assertEq(USDC.balanceOf(owners[0]), amounts[0], "owner withdrew through the account");
        assertEq(USDC.balanceOf(predicted[0]), 0);

        // Nobody else can re-run init on a deployed account.
        vm.expectRevert(abi.encodeWithSelector(NOT_INITIALIZABLE));
        IStartaleSmartAccount(predicted[1]).initializeAccount(
            abi.encode(
                address(evilBootstrap),
                abi.encodeWithSelector(EvilBootstrap.sweep.selector, address(USDC), recipient)
            )
        );
        assertEq(USDC.balanceOf(predicted[1]), amounts[1]);
    }
}
