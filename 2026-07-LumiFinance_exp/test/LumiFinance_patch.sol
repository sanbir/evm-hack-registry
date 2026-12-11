// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the Lumi Finance / Sodium ERC-4337 account drain (Arbitrum, July 2026).
//
// The fix (patch/fix.diff): for the executeWithSodiumAuthSession / executeWithSodiumAuthRecover
// methods, Sodium._validateSignature() returned 0 (valid) as soon as the sessionKey in the
// callData equalled the signer named in the signature. Both are chosen by whoever submits the
// UserOperation, and the Sodium network auth proof that is meant to authorize them was only
// checked later, in the execution phase. validateUserOp() itself already has side effects
// (_approvePaymasterToken approves the paymaster named in paymasterAndData), so the attacker
// got max approvals in the validation phase and let execution fail. The patch also checks the
// auth proof (with the same expiry / recover-nonce rules) inside _validateSignature().
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain implementation's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. Every victim account is a proxy that delegatecalls this
// implementation, so etching the implementation patches all of them.
//
// Run: _shared/run_poc.sh 2026-07-LumiFinance_exp --match-path test/LumiFinance_patch.sol -vv

interface ILumiERC20 {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

interface ISodiumAuthLike {
    function verifyProof(bytes32 messageHash, bytes calldata proof) external view returns (bool);
}

struct UserOp6 {
    address sender;
    uint256 nonce;
    bytes initCode;
    bytes callData;
    uint256 callGasLimit;
    uint256 verificationGasLimit;
    uint256 preVerificationGas;
    uint256 maxFeePerGas;
    uint256 maxPriorityFeePerGas;
    bytes paymasterAndData;
    bytes signature;
}

struct AddSession6 {
    address sessionKey;
    bytes4 sessionUniqueId;
    uint64 sessionExpires;
}

struct SodiumTx {
    uint8 op; // Enum.Operation: 0 = Call
    bool revertOnError;
    uint256 gasLimit;
    address target;
    uint256 value;
    bytes data;
}

interface ISodiumAccount {
    function validateUserOp(UserOp6 calldata userOp, bytes32 userOpHash, uint256 missingAccountFunds)
        external
        returns (uint256);
    function executeWithSodiumAuthSession(AddSession6 calldata s, bytes calldata authProof, SodiumTx[] calldata txs)
        external;
    function isSessionOwner(address owner) external view returns (bool existing, bool isSafe);
}

contract LumiFinancePatchTest is Test {
    address constant EOA = 0xCe1a3BB0b98D0D90C7Dd0620Ab86C9A771888d88;
    address constant ATTACK = 0x56362412AE17cac443AAFBAb4289946Ad958E8a1;
    address constant ENTRYPOINT = 0x5FF137D4b0FDCD49DcA30c7CF57E578a026d2789;
    address constant SODIUM_IMPL = 0xb5BC46dF04dEe31D219E7664122e29EEd9506b8b;
    address constant LUA = 0xc3aBC47863524ced8DAf3ef98d74dd881E131C38;
    address constant LUAUSD = 0x1DD6b5F9281c6B4f043c02A83a46c2772024636c;
    address constant VICTIM = 0x0209d8FCB0C36399EB49E018a245C55fd37D16BD;
    uint256 constant FORK_BLOCK = 483_389_833; // tx1 block - 1, as in test/LumiFinance_exp.sol

    // SecurityManager constants (verified source)
    bytes32 constant NETWORK_AUTH_KEY = 0xe5230392f47deb1a37e1df3b9ee1d04b8a457138ebb1a61edeb61872e6c42322;
    bytes32 constant SECURITY_DOMAIN_SEPARATOR_TYPEHASH =
        0x035aff83d86937d35b32e04f0ddc6ff469290eef2f1b692d8a815c89404d4749;
    bytes32 constant ADD_SESSION_TYPEHASH =
        keccak256("AddSession(address sessionKey,bytes4 sessionUniqueId,uint64 sessionExpires)");

    string constant PATCHED_RUNTIME = "patch/runtime/0xb5bc46df04dee31d219e7664122e29eed9506b8b.hex";

    // Exact on-chain calldata of the two attacker transactions (copied from test/LumiFinance_exp.sol).
    bytes constant TX1_CALLDATA = hex"363e464b000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000006a000000000000000000000000000000000000000000000000000000000000000320000000000000000000000000209d8fcb0c36399eb49e018a245c55fd37d16bd000000000000000000000000a57a32726eba2a57102d82e0859e373bc9e03e72000000000000000000000000a17a64736f8c722dfc1244db8b866f16918fd388000000000000000000000000ee6703fad5fc419b22ec6f52aa780b7e23ca90ac00000000000000000000000043e0d5312e2d239c9d5e35ed7f4d71394b41417b000000000000000000000000971e61d42f64698e244ed00c5b99684a48ec44eb0000000000000000000000007cfca43f79893f6ce813ad971baa5b4a24d7126f0000000000000000000000004cdf6ff7cfb13c38998430e1045a4ee62edb4f8200000000000000000000000087cf6e985cb99029981b47695116cfca7c5974c8000000000000000000000000352e272d564d1d1885d55d8642016fb4bbf1d853000000000000000000000000e098e794677f1530a28fe5a3725c53fe9240d2d70000000000000000000000001adae9d2b8accd14802273a69eb9c2746900a4d9000000000000000000000000a225f7262a654f1fe2518ab8933f1b9d8023d6df00000000000000000000000019ffea8ec0ddb28b372ecb2139606d37644e889b000000000000000000000000e6331e219e7604fa12555f0d3da6366bb4cdb03500000000000000000000000077d66bbf5c671daa02fd95d6c9dcba6248eb3f6d000000000000000000000000b2c6ed7cc559041990cd74ac333aa548b4aa60ae000000000000000000000000dd79d7d724627127182d0fd9ea7de9c6720c328700000000000000000000000089c781ac363fae8daa9aa19b00dfbcd2edeee43d0000000000000000000000003637be137cea7217ed2715c2ceba417bee6d99bf0000000000000000000000006bcf2796a28c9e1c3a6b53c433e7c9e8122211dc000000000000000000000000e3207d535a28a86804a96d0b71cd978eabfbac2a0000000000000000000000009cd3c7460869f592782d7d46d29300814ae3d54300000000000000000000000065ec22bbb0b8cc185e0ccdce0e9394d0271a5e85000000000000000000000000cb6114314aa95002daa501ea4e613a6e54f145cd000000000000000000000000d82ca253469c7de68297e96338941499170e9ed00000000000000000000000008767c8e213be921d469e57a8ca278408a3f898c9000000000000000000000000c651366aae4df1a98e790003f3d717425b50abee000000000000000000000000245d49b3b0375fc0b5d2f25fb6e25d9a21acf432000000000000000000000000c6ebbe3a937a25caebadda6f656b4d99e96d595d00000000000000000000000071523114f220189ef88e299ffe4509858530ed1b000000000000000000000000c000062c689edfb88fecb14a207377f21caaf2fa000000000000000000000000996470622b444988587cd3fa5b5e4f3f7e3f13ba000000000000000000000000f02f13939e6a590fd0a2a701b062b1738e968301000000000000000000000000af11f45b826d7bc5f6cbdd74586a93db8a5f8526000000000000000000000000f63a0815cac1613585e3144ab39ad16b40872ef3000000000000000000000000b143884a22a3f8b78952dcbcdab3e0ccce90f95b00000000000000000000000077cfb1f22ae64ded08c7205802844e2ea7c0733c0000000000000000000000003bd322fc578511ca2e4c6b2003933f57e9a2d1220000000000000000000000008bfb3e2e932059d2d921959d07ee841ebf07a66c0000000000000000000000000244229f7a82b9d6bc70dae73b4cb5b46ca87a5c0000000000000000000000003573dcca88be6c7572e5f55ad57d3fff3584195800000000000000000000000036cef7b6559b98ff3ccf89663cc2c203e08dae2a00000000000000000000000033f452fac9ef93d507e1a1621db5f7bfd910eb1d0000000000000000000000005b33549d0d61786daad7ff87da1f347efcedba2c00000000000000000000000088e8e7f8d95bd52a178197ab0199dde31caa623d000000000000000000000000f73bf94e4288bbbca25c3c021c9e64e5398580f60000000000000000000000009504b0487b4f382c15d28dbb50dae07fdbe5d962000000000000000000000000f1c382508916fa0d3f81b8ce789c3ee9f7f2ed8d00000000000000000000000063b1a66d0d4df6c333907e086945d1dd376cf8eb0000000000000000000000000000000000000000000000000000000000000005000000000000000000000000fd086bc7cd5c481dcc9c85ebe478a1c0b69fcbb9000000000000000000000000c3abc47863524ced8daf3ef98d74dd881e131c380000000000000000000000001dd6b5f9281c6b4f043c02a83a46c2772024636c000000000000000000000000af88d065e77c8cc2239327c5edb3a432268e5831000000000000000000000000ff970a61a04b1ca14834a43f5de4533ebddb5cc8";
    bytes constant TX2_CALLDATA = hex"96e676e5000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000006a000000000000000000000000000000000000000000000000000000000000000320000000000000000000000000209d8fcb0c36399eb49e018a245c55fd37d16bd000000000000000000000000a57a32726eba2a57102d82e0859e373bc9e03e72000000000000000000000000a17a64736f8c722dfc1244db8b866f16918fd388000000000000000000000000ee6703fad5fc419b22ec6f52aa780b7e23ca90ac00000000000000000000000043e0d5312e2d239c9d5e35ed7f4d71394b41417b000000000000000000000000971e61d42f64698e244ed00c5b99684a48ec44eb0000000000000000000000007cfca43f79893f6ce813ad971baa5b4a24d7126f0000000000000000000000004cdf6ff7cfb13c38998430e1045a4ee62edb4f8200000000000000000000000087cf6e985cb99029981b47695116cfca7c5974c8000000000000000000000000352e272d564d1d1885d55d8642016fb4bbf1d853000000000000000000000000e098e794677f1530a28fe5a3725c53fe9240d2d70000000000000000000000001adae9d2b8accd14802273a69eb9c2746900a4d9000000000000000000000000a225f7262a654f1fe2518ab8933f1b9d8023d6df00000000000000000000000019ffea8ec0ddb28b372ecb2139606d37644e889b000000000000000000000000e6331e219e7604fa12555f0d3da6366bb4cdb03500000000000000000000000077d66bbf5c671daa02fd95d6c9dcba6248eb3f6d000000000000000000000000b2c6ed7cc559041990cd74ac333aa548b4aa60ae000000000000000000000000dd79d7d724627127182d0fd9ea7de9c6720c328700000000000000000000000089c781ac363fae8daa9aa19b00dfbcd2edeee43d0000000000000000000000003637be137cea7217ed2715c2ceba417bee6d99bf0000000000000000000000006bcf2796a28c9e1c3a6b53c433e7c9e8122211dc000000000000000000000000e3207d535a28a86804a96d0b71cd978eabfbac2a0000000000000000000000009cd3c7460869f592782d7d46d29300814ae3d54300000000000000000000000065ec22bbb0b8cc185e0ccdce0e9394d0271a5e85000000000000000000000000cb6114314aa95002daa501ea4e613a6e54f145cd000000000000000000000000d82ca253469c7de68297e96338941499170e9ed00000000000000000000000008767c8e213be921d469e57a8ca278408a3f898c9000000000000000000000000c651366aae4df1a98e790003f3d717425b50abee000000000000000000000000245d49b3b0375fc0b5d2f25fb6e25d9a21acf432000000000000000000000000c6ebbe3a937a25caebadda6f656b4d99e96d595d00000000000000000000000071523114f220189ef88e299ffe4509858530ed1b000000000000000000000000c000062c689edfb88fecb14a207377f21caaf2fa000000000000000000000000996470622b444988587cd3fa5b5e4f3f7e3f13ba000000000000000000000000f02f13939e6a590fd0a2a701b062b1738e968301000000000000000000000000af11f45b826d7bc5f6cbdd74586a93db8a5f8526000000000000000000000000f63a0815cac1613585e3144ab39ad16b40872ef3000000000000000000000000b143884a22a3f8b78952dcbcdab3e0ccce90f95b00000000000000000000000077cfb1f22ae64ded08c7205802844e2ea7c0733c0000000000000000000000003bd322fc578511ca2e4c6b2003933f57e9a2d1220000000000000000000000008bfb3e2e932059d2d921959d07ee841ebf07a66c0000000000000000000000000244229f7a82b9d6bc70dae73b4cb5b46ca87a5c0000000000000000000000003573dcca88be6c7572e5f55ad57d3fff3584195800000000000000000000000036cef7b6559b98ff3ccf89663cc2c203e08dae2a00000000000000000000000033f452fac9ef93d507e1a1621db5f7bfd910eb1d0000000000000000000000005b33549d0d61786daad7ff87da1f347efcedba2c00000000000000000000000088e8e7f8d95bd52a178197ab0199dde31caa623d000000000000000000000000f73bf94e4288bbbca25c3c021c9e64e5398580f60000000000000000000000009504b0487b4f382c15d28dbb50dae07fdbe5d962000000000000000000000000f1c382508916fa0d3f81b8ce789c3ee9f7f2ed8d00000000000000000000000063b1a66d0d4df6c333907e086945d1dd376cf8eb0000000000000000000000000000000000000000000000000000000000000005000000000000000000000000fd086bc7cd5c481dcc9c85ebe478a1c0b69fcbb9000000000000000000000000c3abc47863524ced8daf3ef98d74dd881e131c380000000000000000000000001dd6b5f9281c6b4f043c02a83a46c2772024636c000000000000000000000000af88d065e77c8cc2239327c5edb3a432268e5831000000000000000000000000ff970a61a04b1ca14834a43f5de4533ebddb5cc8";

    address[] victims;
    address[] tokens;

    function setUp() public {
        vm.createSelectFork("https://arbitrum-mainnet.infura.io/v3/6c80b4478d644647bcc2671e06966b23", FORK_BLOCK);
        // tx1/tx2 calldata = (address[] victims, address[] tokens)
        bytes memory args = new bytes(TX1_CALLDATA.length - 4);
        for (uint256 i = 0; i < args.length; i++) args[i] = TX1_CALLDATA[i + 4];
        (address[] memory v, address[] memory t) = abi.decode(args, (address[], address[]));
        victims = v;
        tokens = t;
        vm.label(ATTACK, "Attacker Contract");
        vm.label(ENTRYPOINT, "EntryPoint v0.6");
        vm.label(SODIUM_IMPL, "Sodium impl");
    }

    function _applyPatch() internal {
        vm.etch(SODIUM_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _victimTotal(address token) internal view returns (uint256 sum) {
        for (uint256 i = 0; i < victims.length; i++) sum += ILumiERC20(token).balanceOf(victims[i]);
    }

    function _allowancesToAttacker() internal view returns (uint256 n) {
        for (uint256 i = 0; i < victims.length; i++) {
            for (uint256 j = 0; j < tokens.length; j++) {
                if (ILumiERC20(tokens[j]).allowance(victims[i], ATTACK) != 0) n++;
            }
        }
    }

    /// Control: on the original implementation tx1 approves the attacker and tx2 drains.
    function test_vulnerable_drainsSodiumAccounts() public {
        uint256 luaVictims = _victimTotal(LUA);
        uint256 luausdVictims = _victimTotal(LUAUSD);
        uint256 luaBefore = ILumiERC20(LUA).balanceOf(EOA);
        uint256 luausdBefore = ILumiERC20(LUAUSD).balanceOf(EOA);

        vm.startPrank(EOA, EOA);
        (bool ok1,) = ATTACK.call(TX1_CALLDATA);
        require(ok1, "tx1 failed");
        uint256 approvals = _allowancesToAttacker();
        (bool ok2,) = ATTACK.call(TX2_CALLDATA);
        require(ok2, "tx2 failed");
        vm.stopPrank();

        uint256 luaGain = ILumiERC20(LUA).balanceOf(EOA) - luaBefore;
        uint256 luausdGain = ILumiERC20(LUAUSD).balanceOf(EOA) - luausdBefore;
        emit log_named_uint("vulnerable: non-zero allowances to the attacker after tx1", approvals);
        emit log_named_decimal_uint("vulnerable: victims' LUA lost", luaVictims - _victimTotal(LUA), 18);
        emit log_named_decimal_uint("vulnerable: victims' LUAUSD lost", luausdVictims - _victimTotal(LUAUSD), 18);
        emit log_named_decimal_uint("vulnerable: attacker EOA LUA gain", luaGain, 18);
        emit log_named_decimal_uint("vulnerable: attacker EOA LUAUSD gain", luausdGain, 18);
        assertGt(approvals, 0, "tx1 should grant allowances");
        assertGt(luaGain, 0, "attacker should gain LUA");
        assertGt(luausdGain, 0, "attacker should gain LUAUSD");
    }

    /// Patched: the same two transactions. tx1 reverts in validation, no allowance is granted,
    /// tx2 finds nothing to pull and every victim keeps its tokens.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[] memory before = new uint256[](tokens.length);
        for (uint256 j = 0; j < tokens.length; j++) before[j] = _victimTotal(tokens[j]);
        uint256 luaBefore = ILumiERC20(LUA).balanceOf(EOA);
        uint256 luausdBefore = ILumiERC20(LUAUSD).balanceOf(EOA);

        vm.startPrank(EOA, EOA);
        (bool ok1, bytes memory ret1) = ATTACK.call(TX1_CALLDATA);
        emit log_named_bytes("patched: tx1 revert data", ret1);
        assertFalse(ok1, "tx1 must revert");
        assertEq(_allowancesToAttacker(), 0, "no allowance to the attacker");
        (bool ok2,) = ATTACK.call(TX2_CALLDATA);
        vm.stopPrank();
        emit log_named_string("patched: tx2", ok2 ? "succeeded (nothing to pull)" : "reverted");

        for (uint256 j = 0; j < tokens.length; j++) {
            assertEq(_victimTotal(tokens[j]), before[j], "victims keep every token");
        }
        assertEq(ILumiERC20(LUA).balanceOf(EOA), luaBefore, "attacker gains no LUA");
        assertEq(ILumiERC20(LUAUSD).balanceOf(EOA), luausdBefore, "attacker gains no LUAUSD");
        emit log_named_decimal_uint("patched: victims still hold LUA", _victimTotal(LUA), 18);
        emit log_named_decimal_uint("patched: victims still hold LUAUSD", _victimTotal(LUAUSD), 18);
    }

    function _sessionOp(address sessionKey, uint256 pk, AddSession6 memory s, bytes memory proof, SodiumTx[] memory txs)
        internal
        view
        returns (UserOp6 memory op, bytes32 opHash)
    {
        op.sender = VICTIM;
        op.callData = abi.encodeCall(ISodiumAccount.executeWithSodiumAuthSession, (s, proof, txs));
        opHash = keccak256(abi.encode("honest-user-op", op.callData)); // stands in for EntryPoint.getUserOpHash
        bytes32 ethHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", opHash));
        (uint8 v, bytes32 r, bytes32 sg) = vm.sign(pk, ethHash);
        op.signature = abi.encodePacked(bytes1(0x01), sessionKey, r, sg, v);
    }

    function _addSessionMessageHash(AddSession6 memory s) internal pure returns (bytes32) {
        bytes32 domain = keccak256(abi.encode(SECURITY_DOMAIN_SEPARATOR_TYPEHASH, VICTIM));
        bytes32 dataHash = keccak256(abi.encode(ADD_SESSION_TYPEHASH, s));
        return keccak256(abi.encodePacked("\x19\x01", domain, dataHash));
    }

    /// Patched: a session key that the Sodium network auth really authorized still validates
    /// and executes; the same op with a proof the auth rejects now fails validation.
    function test_patched_authorizedSessionStillWorks() public {
        _applyPatch();
        (address key, uint256 pk) = makeAddrAndKey("sessionKey");
        address bob = makeAddr("bob");
        address auth = address(uint160(uint256(vm.load(VICTIM, NETWORK_AUTH_KEY))));
        AddSession6 memory s = AddSession6(key, bytes4(0x12345678), uint64(block.timestamp + 1 days));

        SodiumTx[] memory txs = new SodiumTx[](1);
        txs[0] = SodiumTx(0, true, 0, LUA, 0, abi.encodeWithSignature("approve(address,uint256)", bob, 123));

        bytes memory goodProof = hex"600d";
        bytes memory badProof = hex"0bad";
        bytes32 msgHash = _addSessionMessageHash(s);
        // The Sodium network auth (unverified contract) accepts goodProof and rejects badProof for this message.
        vm.mockCall(auth, abi.encodeCall(ISodiumAuthLike.verifyProof, (msgHash, goodProof)), abi.encode(true));
        vm.mockCall(auth, abi.encodeCall(ISodiumAuthLike.verifyProof, (msgHash, badProof)), abi.encode(false));

        // Rejected proof: validation now fails (it returned 0 before the patch).
        (UserOp6 memory badOp, bytes32 badHash) = _sessionOp(key, pk, s, badProof, txs);
        vm.prank(ENTRYPOINT);
        assertEq(ISodiumAccount(VICTIM).validateUserOp(badOp, badHash, 0), 1, "rejected proof must fail validation");

        // Authorized proof: validation passes and the op executes.
        (UserOp6 memory op, bytes32 opHash) = _sessionOp(key, pk, s, goodProof, txs);
        vm.prank(ENTRYPOINT);
        assertEq(ISodiumAccount(VICTIM).validateUserOp(op, opHash, 0), 0, "authorized session must validate");
        vm.prank(ENTRYPOINT);
        ISodiumAccount(VICTIM).executeWithSodiumAuthSession(s, goodProof, txs);

        (bool existing,) = ISodiumAccount(VICTIM).isSessionOwner(key);
        assertTrue(existing, "session key registered");
        assertEq(ILumiERC20(LUA).allowance(VICTIM, bob), 123, "session tx executed");
    }
}
