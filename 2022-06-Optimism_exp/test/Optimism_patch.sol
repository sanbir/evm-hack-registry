// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Optimism / Wintermute address takeover (June 2022).
//
// The fix (patch/fix.diff): the Gnosis Safe ProxyFactory 1.1.1 loses `createProxy`, the
// method that deploys proxies with plain CREATE. Safe removed it in v1.4.0 ("This method uses
// the CREATE opcode, which is not counterfactual for a specific deployment. This caused user
// errors and lost/stuck funds and is now removed."). What is left deploys with CREATE2 and a
// salt that hashes the initializer, so a proxy address is bound to its setup data.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain factory's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2022-06-Optimism_exp --match-path test/Optimism_patch.sol -vv

interface IProxyFactory {
    function createProxy(address masterCopy, bytes calldata data) external returns (address payable proxy);
    function createProxyWithNonce(address masterCopy, bytes calldata initializer, uint256 saltNonce)
        external
        returns (address payable proxy);
    function proxyCreationCode() external pure returns (bytes memory);
    function proxyRuntimeCode() external pure returns (bytes memory);
}

IProxyFactory constant FACTORY = IProxyFactory(0x76E2cFc1F5Fa8F6a5b3fC4c8F4788F0116861F9B);
address constant MASTER_COPY = 0xE7145dd6287AE53326347f3A6694fCf2954bcD8A; // the PoC's masterCopy argument
address constant VICTIM = 0x4f3a120E72C76c22ae802D129F599BFDbc31cb81; // Wintermute's Safe address

/// The DeFiHackLabs attack from test/Optimism_exp.sol (testExploit), moved into its own
/// contract so it can run against both versions: call createProxy until CREATE lands on
/// the victim address.
contract ReconLoop {
    address public childcontract;
    uint256 public iterations;

    function run() external {
        while (childcontract != VICTIM) {
            childcontract = FACTORY.createProxy(MASTER_COPY, "0x");
            iterations++;
        }
    }
}

/// A minimal master copy with a Safe-style one-time initialiser, for the functionality test.
contract WalletMaster {
    address internal masterCopy; // slot 0, the proxy's own variable
    address public owner;

    function setup(address _owner) external {
        require(owner == address(0), "already initialised");
        owner = _owner;
    }
}

contract OptimismPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x76e2cfc1f5fa8f6a5b3fc4c8f4788f0116861f9b.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8550", 10_607_735);
        vm.label(address(FACTORY), "ProxyFactory");
        vm.label(VICTIM, "Wintermute address");
    }

    function _applyPatch() internal {
        vm.etch(address(FACTORY), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original factory the loop reaches Wintermute's address and an outsider
    /// deploys a contract there.
    function test_vulnerable_victimAddressTaken() public {
        assertEq(VICTIM.code.length, 0, "victim address is empty at the fork block");
        uint64 nonceBefore = vm.getNonce(address(FACTORY));

        ReconLoop loop = new ReconLoop();
        loop.run();

        emit log_named_uint("vulnerable: createProxy calls", loop.iterations());
        emit log_named_uint("vulnerable: factory nonce before", nonceBefore);
        emit log_named_uint("vulnerable: factory nonce after", vm.getNonce(address(FACTORY)));
        emit log_named_uint("vulnerable: code at victim address (bytes)", VICTIM.code.length);
        assertEq(loop.childcontract(), VICTIM, "loop lands on the victim address");
        assertGt(VICTIM.code.length, 0, "an outsider deployed a contract at the victim address");
        assertEq(
            address(uint160(uint256(vm.load(VICTIM, bytes32(0))))),
            MASTER_COPY,
            "the squatted proxy delegates to the attacker-chosen masterCopy"
        );
    }

    /// The patched factory: the same attack reverts on its first call and the victim address
    /// stays empty.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint64 nonceBefore = vm.getNonce(address(FACTORY));

        ReconLoop loop = new ReconLoop();
        vm.expectRevert(bytes(""));
        loop.run();

        emit log_named_uint("patched: factory nonce before", nonceBefore);
        emit log_named_uint("patched: factory nonce after", vm.getNonce(address(FACTORY)));
        emit log_named_uint("patched: code at victim address (bytes)", VICTIM.code.length);
        assertEq(VICTIM.code.length, 0, "victim address must stay empty");
        assertEq(vm.getNonce(address(FACTORY)), nonceBefore, "no proxy was created");
        assertEq(loop.iterations(), 0, "the loop never completed an iteration");
    }

    /// The patched factory still deploys and initialises proxies through createProxyWithNonce,
    /// and the address it gives depends on the initializer, so a different setup cannot land
    /// on someone else's address.
    function test_patched_createProxyWithNonceBindsInitializer() public {
        _applyPatch();
        WalletMaster master = new WalletMaster();
        address alice = makeAddr("alice");
        address mallory = makeAddr("mallory");
        bytes memory aliceInit = abi.encodeWithSelector(WalletMaster.setup.selector, alice);
        bytes memory malloryInit = abi.encodeWithSelector(WalletMaster.setup.selector, mallory);
        uint256 saltNonce = 42;

        bytes32 salt = keccak256(abi.encodePacked(keccak256(aliceInit), saltNonce));
        bytes32 initCodeHash =
            keccak256(abi.encodePacked(FACTORY.proxyCreationCode(), uint256(uint160(address(master)))));
        address predicted =
            address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(FACTORY), salt, initCodeHash)))));

        address payable aliceWallet = FACTORY.createProxyWithNonce(address(master), aliceInit, saltNonce);
        assertEq(aliceWallet, predicted, "CREATE2 address as predicted");
        assertEq(aliceWallet.code, FACTORY.proxyRuntimeCode(), "a standard proxy was deployed");
        assertEq(WalletMaster(aliceWallet).owner(), alice, "initialised in the same call");

        // Same salt nonce, different owner: a different address, Alice's wallet is untouched.
        address payable malloryWallet = FACTORY.createProxyWithNonce(address(master), malloryInit, saltNonce);
        assertTrue(malloryWallet != aliceWallet, "a different initializer gives a different address");
        assertEq(WalletMaster(aliceWallet).owner(), alice, "alice still owns her wallet");

        // Replaying Alice's own deployment cannot create a second contract at her address.
        vm.expectRevert("Create2 call failed");
        FACTORY.createProxyWithNonce(address(master), aliceInit, saltNonce);
    }
}
