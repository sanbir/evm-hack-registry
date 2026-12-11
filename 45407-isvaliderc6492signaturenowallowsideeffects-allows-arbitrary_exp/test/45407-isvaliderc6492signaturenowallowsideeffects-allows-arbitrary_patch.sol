// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Solady PR-1221 applied
// verbatim to isValidERC6492SignatureNowAllowSideEffects. The ERC-6492 "factory" call
// is no longer made by the library (i.e. from the vault); it is handed to Solady's
// non-reverting verifier at 0x0000bc370E4DC924F427d84e2f4B9Ec81626ba7E. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/45407-isvaliderc6492signaturenowallowsideeffects-allows-arbitrary.sol";

/// @dev Honest ERC-1271 smart account: accepts ECDSA signatures by its owner.
contract MockERC1271Wallet {
    address public immutable owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4) {
        if (sig.length != 65) return 0xffffffff;
        bytes32 r = bytes32(sig[0:32]);
        bytes32 s = bytes32(sig[32:64]);
        uint8 v = uint8(sig[64]);
        return ecrecover(hash, v, r, s) == owner ? this.isValidSignature.selector : bytes4(0xffffffff);
    }
}

/// @dev Counterfactual-account factory (what ERC-6492 "prepare" calls are meant for).
contract WalletFactory {
    function deploy(address owner, bytes32 salt) external returns (address) {
        return address(new MockERC1271Wallet{salt: salt}(owner));
    }

    function predict(address owner, bytes32 salt) external view returns (address) {
        bytes32 h = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                salt,
                keccak256(abi.encodePacked(type(MockERC1271Wallet).creationCode, abi.encode(owner)))
            )
        );
        return address(uint160(uint256(h)));
    }
}

// Patch verification for finding 45407 (Solady ERC-6492 AllowSideEffects arbitrary call).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45407-isvaliderc6492signaturenowallowsideeffects-allows-arbitrary_exp.sol (test_sideEffect).
//
// Run (fully local): forge test --offline -vv
contract ERC6492AllowSideEffectsPatchTest is Test {
    address constant VERIFIER = 0x0000bc370E4DC924F427d84e2f4B9Ec81626ba7E;
    address constant NICKS_FACTORY = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    uint256 constant AMOUNT = 1_000e18;
    bytes32 constant MAGIC_6492 = 0x6492649264926492649264926492649264926492649264926492649264926492;

    /// @dev Deploys Solady's non-reverting ERC-6492 verifier exactly as Solady's own test
    ///      does after PR-1221 (same initcode + salt through Nick's CREATE2 factory), and
    ///      checks it lands on the address the patched library calls.
    function _deployVerifier() internal {
        // Nick's deterministic-deployment proxy runtime (as deployed on mainnet).
        vm.etch(
            NICKS_FACTORY,
            hex"7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe03601600081602082378035828234f58015156039578182fd5b8082525050506014600cf3"
        );
        bytes memory initcode =
            hex"6040600b3d3960403df3fe36383d373d3d6020515160208051013d3d515af160203851516084018038385101606037303452813582523838523490601c34355afa34513060e01b141634f3";
        bytes32 salt = 0x0000000000000000000000000000000000000000ebfa269e1c28e801a0dc87e2;
        (bool ok, bytes memory ret) = NICKS_FACTORY.call(abi.encodePacked(salt, initcode));
        require(ok, "nicks create2 failed");
        assertEq(address(bytes20(ret)), VERIFIER, "verifier address");
        assertGt(VERIFIER.code.length, 0, "verifier deployed");
    }

    function _payload(MockERC20 backing, address drainer) internal pure returns (bytes memory) {
        return bytes.concat(
            abi.encode(
                address(backing), abi.encodeWithSignature("transfer(address,uint256)", drainer, AMOUNT), new bytes(0)
            ),
            MAGIC_6492
        );
    }

    /// Same attack (the PoC's Exploit.run()), patched library, real verifier deployed:
    /// the "factory call" now runs from the verifier, which holds no tokens, so the
    /// signature is rejected and the whole run reverts.
    function test_patched_exploitBlocked() public {
        _deployVerifier();
        Exploit exploit = new Exploit();
        MockERC20 backing = exploit.backing();
        SimpleVault vault = exploit.vault();
        DrainerHelper drainer = exploit.drainer();

        vm.expectRevert(bytes("invalid sig"));
        exploit.run();

        assertEq(backing.balanceOf(address(drainer)), 0, "drainer got nothing");
        assertEq(backing.balanceOf(VERIFIER), 0, "verifier holds nothing");
        assertEq(vault.nextNonce(address(drainer)), 0, "nonce not consumed");
        emit log_named_uint("drainer BACKING after patched run", backing.balanceOf(address(drainer)));
    }

    /// The vault is funded in an earlier transaction (a real depositor); the attacker's
    /// crafted payload is then rejected and the deposit stays in the vault.
    function test_patched_fundedVaultKeepsDeposit() public {
        _deployVerifier();
        MockERC20 backing = new MockERC20();
        SimpleVault vault = new SimpleVault(address(backing));
        DrainerHelper drainer = new DrainerHelper(IERC20(address(backing)));
        address depositor = makeAddr("depositor");
        backing.mint(depositor, AMOUNT);
        vm.startPrank(depositor);
        backing.approve(address(vault), type(uint256).max);
        vault.deposit(AMOUNT);
        vm.stopPrank();

        vm.prank(makeAddr("attacker"));
        vm.expectRevert(bytes("invalid sig"));
        vault.transferWithSig(address(drainer), address(drainer), 0, 0, _payload(backing, address(drainer)));

        assertEq(backing.balanceOf(address(vault)), AMOUNT, "vault keeps 1,000");
        assertEq(backing.balanceOf(address(drainer)), 0, "drainer got nothing");
        emit log_named_uint("vault BACKING after attack attempt", backing.balanceOf(address(vault)));
    }

    /// The Playground's local chain has no verifier at the fixed address. The patched
    /// library then simply cannot validate the 6492 payload: same revert, nothing moved.
    function test_patched_exploitBlockedWithoutVerifier() public {
        assertEq(VERIFIER.code.length, 0);
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("invalid sig"));
        exploit.run();
        assertEq(exploit.backing().balanceOf(address(exploit.drainer())), 0, "drainer got nothing");
    }

    /// Honest use 1: a counterfactual (not yet deployed) smart account signs with an
    /// ERC-6492 wrapper; the verifier deploys it through its factory and validates it.
    function test_patched_counterfactualAccountSignatureWorks() public {
        _deployVerifier();
        (address owner, uint256 pk) = makeAddrAndKey("owner");
        WalletFactory factory = new WalletFactory();
        bytes32 salt = bytes32(uint256(7));
        address wallet = factory.predict(owner, salt);
        assertEq(wallet.code.length, 0, "not deployed yet");

        MockERC20 backing = new MockERC20();
        SimpleVault vault = new SimpleVault(address(backing));
        backing.mint(address(this), AMOUNT);
        backing.approve(address(vault), type(uint256).max);
        vault.deposit(AMOUNT);
        vault.transfer(wallet, 400e18); // the account owns 400 vault shares

        address bob = makeAddr("bob");
        bytes32 hash = vault.getHash(wallet, bob, 150e18, 0);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, hash);
        bytes memory sig = bytes.concat(
            abi.encode(address(factory), abi.encodeCall(WalletFactory.deploy, (owner, salt)), abi.encodePacked(r, s, v)),
            MAGIC_6492
        );

        vault.transferWithSig(wallet, bob, 150e18, 0, sig);

        assertGt(wallet.code.length, 0, "verifier deployed the account");
        assertEq(vault.balanceOf(bob), 150e18, "bob received shares");
        assertEq(vault.balanceOf(wallet), 250e18, "account debited");
        assertEq(backing.balanceOf(address(vault)), AMOUNT, "vault backing untouched");
    }

    /// Honest use 2: a deployed smart account (plain ERC-1271 and 6492-wrapped) and an
    /// EOA (ecrecover fallback) both still sign transfers; a wrong signer is rejected.
    function test_patched_deployedAccountAndEoaSignaturesWork() public {
        (address owner, uint256 pk) = makeAddrAndKey("owner");
        (address eoa, uint256 eoaPk) = makeAddrAndKey("eoa");
        (, uint256 otherPk) = makeAddrAndKey("other");
        MockERC1271Wallet wallet = new MockERC1271Wallet(owner);

        MockERC20 backing = new MockERC20();
        SimpleVault vault = new SimpleVault(address(backing));
        backing.mint(address(this), AMOUNT);
        backing.approve(address(vault), type(uint256).max);
        vault.deposit(AMOUNT);
        vault.transfer(address(wallet), 300e18);
        vault.transfer(eoa, 300e18);
        address bob = makeAddr("bob");

        // Deployed account, plain ERC-1271 signature.
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, vault.getHash(address(wallet), bob, 100e18, 0));
        vault.transferWithSig(address(wallet), bob, 100e18, 0, abi.encodePacked(r, s, v));

        // Deployed account, ERC-6492-wrapped signature (factory call not needed, not made).
        (v, r, s) = vm.sign(pk, vault.getHash(address(wallet), bob, 50e18, 1));
        bytes memory wrapped = bytes.concat(
            abi.encode(address(backing), abi.encodeWithSignature("transfer(address,uint256)", bob, AMOUNT), abi.encodePacked(r, s, v)),
            MAGIC_6492
        );
        vault.transferWithSig(address(wallet), bob, 50e18, 1, wrapped);

        // EOA signer.
        (v, r, s) = vm.sign(eoaPk, vault.getHash(eoa, bob, 70e18, 0));
        vault.transferWithSig(eoa, bob, 70e18, 0, abi.encodePacked(r, s, v));

        // Wrong key for the EOA is rejected.
        (v, r, s) = vm.sign(otherPk, vault.getHash(eoa, bob, 1e18, 1));
        vm.expectRevert(bytes("invalid sig"));
        vault.transferWithSig(eoa, bob, 1e18, 1, abi.encodePacked(r, s, v));

        assertEq(vault.balanceOf(bob), 220e18, "bob received 100 + 50 + 70");
        assertEq(vault.balanceOf(address(wallet)), 150e18, "account debited");
        assertEq(vault.balanceOf(eoa), 230e18, "eoa debited");
        assertEq(backing.balanceOf(address(vault)), AMOUNT, "vault backing untouched");
    }
}
