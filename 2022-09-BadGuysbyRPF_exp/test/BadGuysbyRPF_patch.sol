// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for Bad Guys by RPF (Sept 2022), whitelist overmint.
//
// The fix (patch/fix.diff): WhiteListMint() requires `chosenAmount == 1` instead of
// only `chosenAmount > 0`, so a whitelisted wallet (one call, `_numberMinted < 1`)
// mints exactly one NFT. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/Bad_Guys_by_RPF.sol) compiled with the on-chain contract's
// exact compiler settings (v0.8.7, optimizer off); it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2022-09-BadGuysbyRPF_exp --match-path test/BadGuysbyRPF_patch.sol -vv

interface IBadGuysRPF {
    function balanceOf(address owner) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function ownerOf(uint256 tokenId) external view returns (address);
    function flipPauseMinting() external;
    function WhiteListMint(bytes32[] calldata _merkleProof, uint256 chosenAmount) external;
}

contract BadGuysbyRPFPatchTest is Test {
    IBadGuysRPF constant RPF = IBadGuysRPF(0xB84CBAF116eb90fD445Dd5AeAdfab3e807D2CBaC);
    address constant OWNER = 0x09eFF2449882F9e727A8e9498787f8ff81465Ade;
    address constant ATTACKER = 0xBD8A137E79C90063cd5C0DB3Dbabd5CA2eC7e83e; // whitelisted EOA
    string constant PATCHED_RUNTIME = "patch/runtime/0xb84cbaf116eb90fd445dd5aeadfab3e807d2cbac.hex";

    bytes32[] proof;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 15_460_093);
        vm.label(address(RPF), "Bad_Guys_by_RPF");
        vm.label(ATTACKER, "Attacker");

        // anvil_state.json stores the attacker EOA (and the owner) with code "0x00", one
        // byte of code it did not have at this block. ERC721A's _safeMint then treats the
        // attacker as a contract and calls onERC721Received on it, which returns nothing and
        // reverts every mint (this is why test/BadGuysbyRPF_exp.sol fails under run_poc.sh).
        // Restore the real EOA state so mints behave as on mainnet.
        vm.etch(ATTACKER, "");

        // The attacker's real Merkle proof (test/BadGuysbyRPF_exp.sol).
        proof.push(0xa3299324d1c59598e0dfa68de8d8c03d7492d88f6068cdd633a74eb9212e19e5);
        proof.push(0x5dcd197f362a82daaf56545974db26aabfe335be4c7eef015d3d74ccea4bf511);
        proof.push(0x18d716ad7f5113fe53b24a30288c6989dd04e6ad881be58b482d8d58f71c42da);
        proof.push(0x97a98e092a76c15cef3709df2776cf974e2519231e79c9ad97c15a1835c5c4be);
        proof.push(0x171696d6231b4a201927b35fe2dae4b91cefb62bef849a143560ebbb49cee5df);
        proof.push(0xe89305151bbec931414ab9693bf886cf3b96dba00ca338b1c0aaae911b6dff35);
        proof.push(0x69691b91227fa34a7a9a691d355fd6c466370928ddf3d50a347e894970f10079);
        proof.push(0x78299a273b7d50bcb1d75df1694be463b9cc66c6520026b785615c4594dbb1ba);
        proof.push(0xb297db4d926f0ebc26e098afcefa63d1d86d2e047ecbc36357192ef5240ea0ea);
        proof.push(0xb875ced562ca82ce114152c899bbd085d230a17be452243fda43bf995774243e);
        proof.push(0xd284a1831379548ff6bb0b5ad75ce8d0d1fea1cdc7b40b5f8d2e2307c9eda32c);
        proof.push(0x7eff30a405cfce9989fe9d71e346d7b3616fa69b8251782898226268818f63fb);
        proof.push(0x651ec4246f6e842692770a6ebd63396b4d62b52a3406522a02f182b8a16ba48c);
        proof.push(0xee17656e8a839ac096dd5905744ada01278fc49b978260e9e3ddd92223cc18d7);
        proof.push(0xce5c61c22a5d840c02b32aaebf73c9bc3c3d71c49f22b22c4f3cae4aa1fd557b);

        // The mint went live one block later; reproduce the owner's unpause, as the PoC does.
        vm.prank(OWNER);
        RPF.flipPauseMinting();
    }

    function _applyPatch() internal {
        vm.etch(address(RPF), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code one whitelisted wallet mints 400 NFTs in one call.
    function test_vulnerable_whitelistOvermint() public {
        uint256 supplyBefore = RPF.totalSupply();
        assertEq(RPF.balanceOf(ATTACKER), 0);
        vm.prank(ATTACKER);
        RPF.WhiteListMint(proof, 400);
        emit log_named_uint("vulnerable: attacker NFTs", RPF.balanceOf(ATTACKER));
        emit log_named_uint("vulnerable: totalSupply before", supplyBefore);
        emit log_named_uint("vulnerable: totalSupply after", RPF.totalSupply());
        assertEq(RPF.balanceOf(ATTACKER), 400, "one wallet minted 400");
        assertEq(RPF.totalSupply(), supplyBefore + 400);
    }

    /// The patched contract: the same call reverts and no NFT is minted.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = RPF.totalSupply();
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("One NFT per whitelisted wallet"));
        RPF.WhiteListMint(proof, 400);
        emit log_named_uint("patched: attacker NFTs", RPF.balanceOf(ATTACKER));
        emit log_named_uint("patched: totalSupply", RPF.totalSupply());
        assertEq(RPF.balanceOf(ATTACKER), 0, "attacker minted nothing");
        assertEq(RPF.totalSupply(), supplyBefore, "totalSupply unchanged");
        assertEq(supplyBefore, 758);
    }

    /// The patch keeps the whitelist mint working: a whitelisted wallet claims exactly one
    /// NFT, cannot claim again, and non-whitelisted callers are still rejected.
    function test_patched_whitelistClaimsOneNft() public {
        _applyPatch();
        uint256 supplyBefore = RPF.totalSupply();

        vm.prank(ATTACKER);
        RPF.WhiteListMint(proof, 1);
        assertEq(RPF.balanceOf(ATTACKER), 1, "whitelisted wallet got one NFT");
        assertEq(RPF.ownerOf(supplyBefore), ATTACKER, "next token id minted to it");
        assertEq(RPF.totalSupply(), supplyBefore + 1);

        // A second claim from the same wallet is still blocked by the existing guard.
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Already Claimed"));
        RPF.WhiteListMint(proof, 1);

        // Zero is rejected by the same check that used to reject it.
        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(bytes("One NFT per whitelisted wallet"));
        RPF.WhiteListMint(proof, 0);

        // A wallet that is not on the list cannot use someone else's proof.
        vm.prank(stranger);
        vm.expectRevert(bytes("Invalid Proof"));
        RPF.WhiteListMint(proof, 1);

        assertEq(RPF.totalSupply(), supplyBefore + 1, "only the one honest NFT was minted");
    }
}
