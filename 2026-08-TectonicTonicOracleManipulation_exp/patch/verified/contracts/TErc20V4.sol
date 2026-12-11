pragma solidity ^0.5.16;

import "./TErc20V3.sol";

/**
 * @title Tectonic's TErc20 Contract v4
 * @notice TTokens which wrap an EIP-20 underlying
 * @author Tectonic
 */
contract TErc20V4 is TErc20V3 {

    function tERC20Version() external pure returns (uint8) {
        return 4;
    }

    function setTectonicBoostAddress(address _tectonicBoostAddress) external {
        // Check caller is admin
        require(msg.sender == admin, "admin only");

        tectonicBoostAddress = _tectonicBoostAddress;
    }

    function updateXTonicBoostAmount(address tToken, address user, uint8 boostType) internal {
        if (tectonicBoostAddress == address(0)) {
            return;
        }
        ITectonicBoost(tectonicBoostAddress).updateAmount(tToken, user, boostType);
    }
}

interface ITectonicBoost {
    function updateAmount(address tToken, address user, uint8 boostType) external;
}
