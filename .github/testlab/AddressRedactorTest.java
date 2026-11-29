package com.vps2vpn.testlab;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

public class AddressRedactorTest {
    public static void main(String[] arguments) throws Exception {
        int cases = 0;
        for (String line : Files.readAllLines(Path.of(arguments[0]), StandardCharsets.UTF_8)) {
            String[] parts = line.split("\t", -1);
            if (parts.length != 2) throw new AssertionError("invalid fixture");
            String actual = AddressRedactor.redact(parts[0]);
            if (!parts[1].equals(actual)) {
                throw new AssertionError("case " + cases + ": " + actual);
            }
            cases++;
        }
        System.out.println(cases + " address redaction cases passed");
    }
}
