# SentencePiece sets bundle identifiers for its unused CLI targets on iOS.
# Those are Xcode-only build settings. Our Ninja build links static libraries.
if(NOT COMMAND set_xcode_property)
    function(set_xcode_property)
    endfunction()
endif()
