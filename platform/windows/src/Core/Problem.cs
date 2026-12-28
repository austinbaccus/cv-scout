namespace CVScout.Core;

/// <summary>Why something can't be done. The message is written for the person or the agent who asked.</summary>
public sealed class Problem(string message) : Exception(message);
