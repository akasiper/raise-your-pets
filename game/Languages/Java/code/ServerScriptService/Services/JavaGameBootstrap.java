package com.siper_studios.raise_your_pets.server;

public class JavaGameBootstrap {
	public static final String LANGUAGE = "java";

	public static int add(int a, int b) {
		return a + b;
	}

	public static String start(String worldName) {
		int players = 0;
		players = players + 1;
		if (players > 0) {
			System.out.println("Java compiler mapped into ServerScriptService for " + worldName);
		}
		return "boot:" + worldName;
	}

	public static void main(String[] args) {
		start("RaiseYourPets");
	}
}
