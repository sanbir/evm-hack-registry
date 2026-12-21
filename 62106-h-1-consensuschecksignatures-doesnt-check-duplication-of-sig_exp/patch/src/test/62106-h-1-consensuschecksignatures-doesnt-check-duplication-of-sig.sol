// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { bool public accepted; uint256 public uniqueSigners; event Proof(uint256 supplied,uint256 unique);
    function run() external { uint256 threshold=2; address signer=address(0xBEEF); address[] memory signatures=new address[](2); signatures[0]=signer; signatures[1]=signer;
        // @> if (signatures.length == 0 || signatures.length < $.threshold) return false;
        accepted=checkSignatures(signatures,threshold); uniqueSigners=1; emit Proof(signatures.length,uniqueSigners); require(accepted&&uniqueSigners<threshold,"dedup check"); }

    /// @dev FIX: reject duplicate or out-of-order signers, matching Consensus.checkSignatures after mellow-finance/flexible-vaults#5.
    function checkSignatures(address[] memory signatures, uint256 threshold) public pure returns (bool) {
        if (signatures.length == 0 || signatures.length < threshold) return false;
        for (uint256 i = 0; i < signatures.length; i++) {
            if (i > 0 && signatures[i - 1] >= signatures[i]) {
                return false; // Duplicate or out-of-order signers
            }
        }
        return true;
    }
}
